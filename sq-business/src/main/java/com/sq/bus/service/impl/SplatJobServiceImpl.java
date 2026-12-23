package com.sq.bus.service.impl;

import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.sq.bus.config.AlbumProperties;
import com.sq.bus.constants.AlbumDeleted;
import com.sq.bus.domain.BizPhoto;
import com.sq.bus.domain.BizSplatJob;
import com.sq.bus.domain.vo.SplatJobStatusVo;
import com.sq.bus.mapper.BizSplatJobMapper;
import com.sq.bus.service.IBizAlbumService;
import com.sq.bus.service.IBizPhotoService;
import com.sq.bus.service.ISplatJobService;
import com.sq.bus.utils.ExternalMediaTools;
import com.sq.bus.utils.PhotoFieldUtils;
import com.sq.common.utils.StringUtils;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.stereotype.Service;
import org.springframework.web.multipart.MultipartFile;

import javax.annotation.PreDestroy;
import java.io.BufferedReader;
import java.io.File;
import java.io.InputStreamReader;
import java.io.RandomAccessFile;
import java.nio.charset.Charset;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.nio.file.StandardOpenOption;
import java.security.MessageDigest;
import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.Locale;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Semaphore;
import java.util.concurrent.ThreadFactory;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

/**
 * 本机 3D 高斯重建：选相册视频 → 调用 splat-worker 管线 → 轮询状态。
 */
@Service
public class SplatJobServiceImpl implements ISplatJobService {

    private static final Logger log = LoggerFactory.getLogger(SplatJobServiceImpl.class);
    private static final ObjectMapper JSON = new ObjectMapper();

    public static final String STATUS_PENDING = "pending";
    public static final String STATUS_RUNNING = "running";
    public static final String STATUS_READY = "ready";
    public static final String STATUS_FAILED = "failed";
    public static final String STATUS_CANCELLED = "cancelled";
    public static final String STATUS_NONE = "none";

    /** 相册内 3D 高斯 PLY */
    public static final int FILE_TYPE_SPLAT = 3;
    public static final String ORIGIN_SPLAT_3D = "splat_3d";

    @Autowired
    private AlbumProperties albumProperties;

    @Autowired
    private IBizPhotoService photoService;

    @Autowired
    private IBizAlbumService albumService;

    @Autowired
    private BizSplatJobMapper splatJobMapper;

    private final AtomicInteger threadSeq = new AtomicInteger(0);
    private final ExecutorService executor = Executors.newCachedThreadPool(new ThreadFactory() {
        @Override
        public Thread newThread(Runnable r) {
            Thread t = new Thread(r, "splat-job-" + threadSeq.incrementAndGet());
            t.setDaemon(true);
            return t;
        }
    });

    private volatile Semaphore semaphore;
    private volatile Process currentProcess;
    private volatile Long currentPhotoId;

    /** nvidia-smi 探测缓存（避免每次 status 都拉进程） */
    private volatile GpuProbe cachedGpuProbe;
    private volatile long cachedGpuProbeAtMs;

    private Semaphore semaphore() {
        if (semaphore == null) {
            synchronized (this) {
                if (semaphore == null) {
                    AlbumProperties.SplatConfig cfg = albumProperties.getSplat();
                    int n = cfg == null ? 1 : Math.max(1, cfg.getConcurrency());
                    semaphore = new Semaphore(n);
                }
            }
        }
        return semaphore;
    }

    @PreDestroy
    public void shutdown() {
        try {
            Process p = currentProcess;
            if (p != null) {
                p.destroy();
            }
        } catch (Exception ignore) {
            /* ignore */
        }
        executor.shutdownNow();
    }

    @Override
    public SplatJobStatusVo status(Long photoId) {
        SplatJobStatusVo vo = new SplatJobStatusVo();
        vo.setPhotoId(photoId);
        AlbumProperties.SplatConfig cfg = albumProperties.getSplat();
        vo.setEnabled(cfg == null || cfg.isEnabled());
        if (photoId == null) {
            vo.setStatus(STATUS_NONE);
            vo.setMessage("缺少 photoId");
            fillStreetCapability(vo);
            return vo;
        }
        Long sourceId = resolveSourceVideoId(photoId);
        vo.setPhotoId(sourceId);
        BizPhoto albumPly = findAlbumSplatPhoto(sourceId);
        if (albumPly != null) {
            vo.setResultPhotoId(albumPly.getPhotoId());
        } else {
            // 外部导入的独立 3D 条目（无 source 视频）
            BizPhoto self = photoService.getById(photoId);
            if (self != null && self.getFileType() != null && self.getFileType() == FILE_TYPE_SPLAT) {
                vo.setResultPhotoId(self.getPhotoId());
                albumPly = self;
            }
        }
        BizSplatJob job = latestJob(sourceId);
        if (job == null) {
            File ply = resolvePlyFile(photoId);
            if (ply != null && ply.isFile()) {
                vo.setStatus(STATUS_READY);
                vo.setStep("done");
                vo.setPlyReady(true);
                vo.setMessage(albumPly != null ? "已写入相册" : "已有本地 PLY 产物");
                fillImuFields(vo, sourceId);
                fillStreetCapability(vo);
                return vo;
            }
            vo.setStatus(STATUS_NONE);
            vo.setMessage("尚未开始重建");
            fillImuFields(vo, sourceId);
            if (Boolean.TRUE.equals(vo.getImuReady())) {
                vo.setHint("已关联 IMU：开始重建时将按陀螺仪运动选帧");
            }
            fillStreetCapability(vo);
            return vo;
        }
        refreshFromStatusJson(job);
        SplatJobStatusVo out = toVo(job, vo.isEnabled());
        fillImuFields(out, sourceId);
        fillStreetCapability(out);
        if (albumPly != null) {
            out.setResultPhotoId(albumPly.getPhotoId());
        }
        return out;
    }

    @Override
    public SplatJobStatusVo start(Long photoId, String operator, String quality, String inputType,
                                  java.util.List<Long> extraPhotoIds, String reconstructMode) {
        AlbumProperties.SplatConfig cfg = albumProperties.getSplat();
        if (cfg == null || !cfg.isEnabled()) {
            SplatJobStatusVo vo = status(photoId);
            vo.setEnabled(false);
            vo.setMessage("本地 3D 重建未启用（album.splat.enabled=false）");
            return vo;
        }
        final String qualityNorm = normalizeQuality(quality);
        final String inputTypeNorm = normalizeInputType(inputType);
        final String modeNorm = normalizeReconstructMode(reconstructMode);
        final boolean streetMode = "street".equals(modeNorm);

        File script;
        if (streetMode) {
            StreetCapability cap = evaluateStreetCapability(cfg);
            if (!cap.available) {
                SplatJobStatusVo vo = status(photoId);
                vo.setStatus(STATUS_FAILED);
                vo.setMessage(cap.reason);
                fillStreetCapability(vo);
                return vo;
            }
            script = resolveStreetPipelineScript(cfg);
            if (script == null || !script.isFile()) {
                SplatJobStatusVo vo = status(photoId);
                vo.setStatus(STATUS_FAILED);
                vo.setMessage("长街景脚本不存在。请配置 album.splat.street-pipeline-script，或放好 splat-worker/run_pipeline_street.ps1");
                return vo;
            }
            if (StringUtils.isEmpty(cfg.getVggtRoot()) || !new File(cfg.getVggtRoot()).isDirectory()) {
                SplatJobStatusVo vo = status(photoId);
                vo.setStatus(STATUS_FAILED);
                vo.setMessage("未配置或找不到 VGGT-Long++ 目录: " + nullToEmpty(cfg.getVggtRoot())
                        + "（请 clone 到该路径并下载权重，见 splat-worker/README-street.md）");
                return vo;
            }
        } else {
            if (StringUtils.isEmpty(cfg.getPipelineScript())) {
                SplatJobStatusVo vo = status(photoId);
                vo.setStatus(STATUS_FAILED);
                vo.setMessage("未配置 album.splat.pipeline-script（run_pipeline.ps1）");
                return vo;
            }
            script = new File(cfg.getPipelineScript());
            if (!script.isFile()) {
                SplatJobStatusVo vo = status(photoId);
                vo.setStatus(STATUS_FAILED);
                vo.setMessage("管线脚本不存在: " + cfg.getPipelineScript());
                return vo;
            }
            if (StringUtils.isEmpty(cfg.getColmapPath()) || !new File(cfg.getColmapPath()).isFile()) {
                SplatJobStatusVo vo = status(photoId);
                vo.setStatus(STATUS_FAILED);
                vo.setMessage("未安装 COLMAP 或路径不对，请放到: " + nullToEmpty(cfg.getColmapPath())
                        + "（下载 colmap-x64-windows-nocuda.zip 解压到 D:/tools/COLMAP/）");
                return vo;
            }
            if (StringUtils.isEmpty(cfg.getBrushPath()) || !new File(cfg.getBrushPath()).isFile()) {
                SplatJobStatusVo vo = status(photoId);
                vo.setStatus(STATUS_FAILED);
                vo.setMessage("未安装 Brush 或路径不对，请放到: " + nullToEmpty(cfg.getBrushPath())
                        + "（下载 brush-app Windows zip 解压到 D:/tools/brush/）");
                return vo;
            }
        }
        String ffmpegCheck = StringUtils.isNotEmpty(albumProperties.getFfmpegPath())
                ? albumProperties.getFfmpegPath()
                : ExternalMediaTools.ffmpeg();
        if (StringUtils.isEmpty(ffmpegCheck) || !new File(ffmpegCheck).isFile()) {
            SplatJobStatusVo vo = status(photoId);
            vo.setStatus(STATUS_FAILED);
            vo.setMessage("找不到 ffmpeg: " + nullToEmpty(ffmpegCheck));
            return vo;
        }

        Long sourceId = resolveSourceVideoId(photoId);
        BizPhoto photo = photoService.getById(sourceId);
        if (photo == null) {
            SplatJobStatusVo vo = new SplatJobStatusVo();
            vo.setPhotoId(photoId);
            vo.setEnabled(true);
            vo.setStatus(STATUS_FAILED);
            vo.setMessage("照片不存在");
            return vo;
        }
        if (photo.getFileType() == null || photo.getFileType() != 2) {
            SplatJobStatusVo vo = status(sourceId);
            vo.setStatus(STATUS_FAILED);
            vo.setMessage("仅支持视频（fileType=2）或其生成的 3D 条目");
            return vo;
        }
        if (StringUtils.isEmpty(photo.getFilePath())) {
            SplatJobStatusVo vo = status(sourceId);
            vo.setStatus(STATUS_FAILED);
            vo.setMessage("视频缺少本机路径");
            return vo;
        }
        File video = new File(photo.getFilePath());
        if (!video.isFile()) {
            SplatJobStatusVo vo = status(sourceId);
            vo.setStatus(STATUS_FAILED);
            vo.setMessage("本机找不到视频文件: " + photo.getFilePath());
            return vo;
        }

        java.util.List<File> extraVideos;
        try {
            extraVideos = resolveExtraVideos(photo, extraPhotoIds);
        } catch (IllegalArgumentException ex) {
            SplatJobStatusVo vo = status(sourceId);
            vo.setStatus(STATUS_FAILED);
            vo.setMessage(ex.getMessage());
            return vo;
        }

        BizSplatJob existing = latestJob(sourceId);
        if (existing != null && (STATUS_PENDING.equals(existing.getStatus()) || STATUS_RUNNING.equals(existing.getStatus()))) {
            return toVo(existing, true);
        }

        if (!semaphore().tryAcquire()) {
            SplatJobStatusVo vo = status(photoId);
            vo.setStatus(STATUS_PENDING);
            vo.setMessage("已有重建任务在跑（1050 Ti 建议串行），请稍后再试");
            return vo;
        }

        Date now = new Date();
        File jobDir = resolveJobDir(sourceId);
        // 重新开跑：清掉旧中间产物与历史任务行，只留空目录 + 新记录
        wipeJobDir(jobDir);
        if (!jobDir.exists() && !jobDir.mkdirs()) {
            SplatJobStatusVo vo = status(sourceId);
            vo.setStatus(STATUS_FAILED);
            vo.setMessage("无法创建任务目录: " + jobDir.getAbsolutePath());
            semaphore().release();
            return vo;
        }
        splatJobMapper.delete(new LambdaQueryWrapper<BizSplatJob>().eq(BizSplatJob::getPhotoId, sourceId));
        String jobDirPath = jobDir.getAbsolutePath();
        BizSplatJob job = new BizSplatJob();
        job.setPhotoId(sourceId);
        job.setAlbumId(photo.getAlbumId());
        job.setStatus(STATUS_PENDING);
        job.setStep("queued");
        String queueMsg;
        if (streetMode) {
            queueMsg = "已排队（长街景 / VGGT-Long++）";
        } else if (extraVideos.isEmpty()) {
            queueMsg = "已排队，等待本机 Worker";
        } else {
            queueMsg = "已排队（主视频 + " + extraVideos.size() + " 段补拍）";
        }
        job.setMessage(queueMsg);
        job.setJobDir(jobDirPath);
        job.setPlyRel("point_cloud.ply");
        job.setCoverRel(null);
        job.setCreateBy(operator);
        job.setCreateTime(now);
        job.setUpdateTime(now);
        splatJobMapper.insert(job);

        final Long jobId = job.getJobId();
        final java.util.List<File> extrasFinal = streetMode
                ? java.util.Collections.<File>emptyList()
                : extraVideos;
        final java.util.List<Long> extraIdsFinal = (streetMode || extraPhotoIds == null)
                ? java.util.Collections.<Long>emptyList()
                : new java.util.ArrayList<Long>(extraPhotoIds);
        final String modeFinal = modeNorm;
        executor.execute(() -> runPipeline(jobId, sourceId, video, extrasFinal, extraIdsFinal, script, cfg,
                qualityNorm, inputTypeNorm, modeFinal));
        return status(sourceId);
    }

    /**
     * 供 Worker GPS 定尺：每段视频的路径与相册坐标（至少两段有效且相距足够远才能估米制尺度）。
     */
    private void writeVideosMetaJson(File jobDir, Long primaryPhotoId, File primaryVideo,
                                     java.util.List<Long> extraPhotoIds) {
        try {
            com.fasterxml.jackson.databind.node.ObjectNode root = JSON.createObjectNode();
            com.fasterxml.jackson.databind.node.ArrayNode videos = root.putArray("videos");
            BizPhoto primary = photoService.getById(primaryPhotoId);
            appendVideoMeta(videos, 0, primaryPhotoId, primaryVideo, primary);
            if (extraPhotoIds != null) {
                int idx = 1;
                java.util.LinkedHashSet<Long> seen = new java.util.LinkedHashSet<Long>();
                for (Long id : extraPhotoIds) {
                    if (id == null || !seen.add(id) || id.equals(primaryPhotoId)) {
                        continue;
                    }
                    BizPhoto p = photoService.getById(id);
                    if (p == null || p.getFileType() == null || p.getFileType() != 2
                            || StringUtils.isEmpty(p.getFilePath())) {
                        continue;
                    }
                    File f = new File(p.getFilePath());
                    if (!f.isFile()) {
                        continue;
                    }
                    appendVideoMeta(videos, idx++, id, f, p);
                    if (idx > 5) {
                        break;
                    }
                }
            }
            File out = new File(jobDir, "videos_meta.json");
            JSON.writerWithDefaultPrettyPrinter().writeValue(out, root);
        } catch (Exception e) {
            log.warn("write videos_meta.json failed: {}", e.getMessage());
        }
    }

    private void appendVideoMeta(com.fasterxml.jackson.databind.node.ArrayNode videos, int index,
                                 Long photoId, File file, BizPhoto photo) {
        com.fasterxml.jackson.databind.node.ObjectNode node = videos.addObject();
        node.put("index", index);
        node.put("photoId", photoId == null ? 0L : photoId);
        node.put("path", file.getAbsolutePath());
        if (photo != null && photo.getLatitude() != null && photo.getLongitude() != null) {
            node.put("lat", photo.getLatitude().doubleValue());
            node.put("lng", photo.getLongitude().doubleValue());
        } else {
            node.putNull("lat");
            node.putNull("lng");
        }
    }

    private java.util.List<File> resolveExtraVideos(BizPhoto primary, java.util.List<Long> extraPhotoIds) {
        java.util.List<File> out = new java.util.ArrayList<File>();
        if (extraPhotoIds == null || extraPhotoIds.isEmpty()) {
            return out;
        }
        java.util.LinkedHashSet<Long> seen = new java.util.LinkedHashSet<Long>();
        for (Long id : extraPhotoIds) {
            if (id == null || !seen.add(id)) {
                continue;
            }
            if (primary.getPhotoId() != null && primary.getPhotoId().equals(id)) {
                continue;
            }
            BizPhoto p = photoService.getById(id);
            if (p == null || (p.getDeleted() != null && p.getDeleted() != AlbumDeleted.NORMAL)) {
                throw new IllegalArgumentException("附加视频不存在: " + id);
            }
            if (primary.getAlbumId() != null && p.getAlbumId() != null && !primary.getAlbumId().equals(p.getAlbumId())) {
                throw new IllegalArgumentException("附加视频必须属于同一相册");
            }
            if (p.getFileType() == null || p.getFileType() != 2) {
                throw new IllegalArgumentException("附加素材必须是视频: " + (p.getFileName() != null ? p.getFileName() : id));
            }
            if (StringUtils.isEmpty(p.getFilePath()) || !new File(p.getFilePath()).isFile()) {
                throw new IllegalArgumentException("找不到附加视频文件: " + (p.getFileName() != null ? p.getFileName() : id));
            }
            out.add(new File(p.getFilePath()));
            if (out.size() >= 5) {
                break;
            }
        }
        return out;
    }

    @Override
    public BizPhoto importPly(Long albumId, MultipartFile file, Long sourcePhotoId, String operator) throws Exception {
        if (albumId == null) {
            throw new IllegalArgumentException("缺少 albumId");
        }
        if (file == null || file.isEmpty()) {
            throw new IllegalArgumentException("请上传 PLY 文件");
        }
        String original = file.getOriginalFilename();
        if (StringUtils.isEmpty(original) || !original.toLowerCase(Locale.ROOT).endsWith(".ply")) {
            throw new IllegalArgumentException("仅支持 .ply 文件（可用 OOOSplat 导出的 final.ply）");
        }
        // 简单校验 ply 魔数
        byte[] head = new byte[4];
        try (java.io.InputStream in = file.getInputStream()) {
            int n = in.read(head);
            if (n < 3 || head[0] != 'p' || head[1] != 'l' || head[2] != 'y') {
                throw new IllegalArgumentException("不是有效的 PLY 文件");
            }
        }
        String uploadRoot = albumProperties.getUploadPath();
        if (StringUtils.isEmpty(uploadRoot)) {
            uploadRoot = "D:/uploadPath/album/upload";
        }
        String datePath = new SimpleDateFormat("yyyy/MM/dd").format(new Date());
        File dir = new File(uploadRoot, datePath);
        if (!dir.exists() && !dir.mkdirs()) {
            throw new IllegalStateException("无法创建相册目录: " + dir.getAbsolutePath());
        }
        String base = original;
        int slash = Math.max(base.lastIndexOf('/'), base.lastIndexOf('\\'));
        if (slash >= 0) {
            base = base.substring(slash + 1);
        }
        String savedName = System.currentTimeMillis() + "_" + PhotoFieldUtils.safeFileName(base, 140);
        File dest = new File(dir, savedName);
        file.transferTo(dest);

        BizPhoto source = null;
        if (sourcePhotoId != null) {
            source = photoService.getById(resolveSourceVideoId(sourcePhotoId));
            if (source != null && source.getAlbumId() != null && !source.getAlbumId().equals(albumId)) {
                throw new IllegalArgumentException("源媒体不属于该相册");
            }
        }

        String md5 = md5Hex(dest);
        String fileUrl = "/album/files/upload/" + datePath + "/" + savedName;
        Date now = new Date();
        BizPhoto photo = new BizPhoto();
        photo.setAlbumId(albumId);
        photo.setFileName(PhotoFieldUtils.safeFileName(base, 160));
        photo.setFilePath(dest.getAbsolutePath());
        photo.setFileUrl(fileUrl);
        photo.setFileSize(dest.length());
        photo.setFileType(FILE_TYPE_SPLAT);
        photo.setOriginType(ORIGIN_SPLAT_3D);
        photo.setMd5(md5);
        photo.setSortOrder(0);
        photo.setDeleted(AlbumDeleted.NORMAL);
        photo.setCreateBy(operator);
        photo.setCreateTime(now);
        photo.setUpdateTime(now);
        photo.setRemark("导入的外部 3D 高斯（如 OOOSplat）");
        if (source != null) {
            photo.setSourcePhotoId(source.getPhotoId());
            photo.setThumbUrl(source.getThumbUrl());
            photo.setShootTime(source.getShootTime());
            photo.setLatitude(source.getLatitude());
            photo.setLongitude(source.getLongitude());
            photo.setAddress(source.getAddress());
            photo.setProvince(source.getProvince());
            photo.setCity(source.getCity());
            photo.setDistrict(source.getDistrict());
        }
        PhotoFieldUtils.clamp(photo);
        photoService.save(photo);
        albumService.refreshAlbumStats(albumId);
        log.info("imported external splat photoId={} albumId={}", photo.getPhotoId(), albumId);
        return photo;
    }

    private static String normalizeQuality(String quality) {
        if (StringUtils.isEmpty(quality)) {
            return "balanced";
        }
        String q = quality.trim().toLowerCase(Locale.ROOT);
        if ("fast".equals(q) || "quick".equals(q) || "快速".equals(quality.trim())) {
            return "fast";
        }
        if ("fine".equals(q) || "high".equals(q) || "精细".equals(quality.trim())) {
            return "fine";
        }
        return "balanced";
    }

    private static String normalizeInputType(String inputType) {
        if (StringUtils.isEmpty(inputType)) {
            return "auto";
        }
        String t = inputType.trim().toLowerCase(Locale.ROOT);
        if ("pano".equals(t) || "panorama".equals(t) || "erp".equals(t) || "全景".equals(inputType.trim())) {
            return "pano";
        }
        if ("perspective".equals(t) || "normal".equals(t) || "普通".equals(inputType.trim())) {
            return "perspective";
        }
        return "auto";
    }

    /** traditional（默认）/ street（长街景 VGGT） */
    private static String normalizeReconstructMode(String mode) {
        if (StringUtils.isEmpty(mode)) {
            return "traditional";
        }
        String m = mode.trim().toLowerCase(Locale.ROOT);
        if ("street".equals(m) || "vggt".equals(m) || "long".equals(m)
                || "长街景".equals(mode.trim()) || "街景".equals(mode.trim())) {
            return "street";
        }
        return "traditional";
    }

    private File resolveStreetPipelineScript(AlbumProperties.SplatConfig cfg) {
        if (cfg == null) {
            return null;
        }
        if (StringUtils.isNotEmpty(cfg.getStreetPipelineScript())) {
            File f = new File(cfg.getStreetPipelineScript());
            if (f.isFile()) {
                return f;
            }
        }
        if (StringUtils.isNotEmpty(cfg.getPipelineScript())) {
            File trad = new File(cfg.getPipelineScript());
            File sibling = new File(trad.getParentFile(), "run_pipeline_street.ps1");
            if (sibling.isFile()) {
                return sibling;
            }
        }
        return null;
    }

    private void fillStreetCapability(SplatJobStatusVo vo) {
        if (vo == null) {
            return;
        }
        StreetCapability cap = evaluateStreetCapability(albumProperties.getSplat());
        vo.setStreetAvailable(cap.available);
        vo.setStreetUnavailableReason(cap.available ? null : cap.reason);
        vo.setGpuName(cap.gpuName);
        vo.setGpuVramMb(cap.vramMb > 0 ? Integer.valueOf(cap.vramMb) : null);
    }

    private StreetCapability evaluateStreetCapability(AlbumProperties.SplatConfig cfg) {
        int minMb = 6144;
        if (cfg != null && cfg.getStreetMinVramMb() > 0) {
            minMb = cfg.getStreetMinVramMb();
        }
        GpuProbe gpu = detectGpuCached();
        StreetCapability out = new StreetCapability();
        out.gpuName = gpu.name;
        out.vramMb = gpu.vramMb;
        if (!gpu.found) {
            out.available = false;
            out.reason = "未检测到 NVIDIA 显卡（需 nvidia-smi）。长街景不可用，请改用「传统」重建。";
            return out;
        }
        if (gpu.vramMb > 0 && gpu.vramMb < minMb) {
            out.available = false;
            String vramLabel = gpu.vramMb >= 1024
                    ? String.format(Locale.ROOT, "%.0fGB", gpu.vramMb / 1024.0)
                    : (gpu.vramMb + "MB");
            String needLabel = String.format(Locale.ROOT, "%.0fGB", minMb / 1024.0);
            out.reason = "当前显卡「" + gpu.name + "」（约 " + vramLabel
                    + "）显存不足，长街景需约 " + needLabel
                    + "+（推荐 RTX 4060 8GB）。请改用「传统」重建。";
            return out;
        }
        out.available = true;
        out.reason = null;
        return out;
    }

    private GpuProbe detectGpuCached() {
        long now = System.currentTimeMillis();
        GpuProbe cached = cachedGpuProbe;
        if (cached != null && (now - cachedGpuProbeAtMs) < 60_000L) {
            return cached;
        }
        synchronized (this) {
            if (cachedGpuProbe != null && (System.currentTimeMillis() - cachedGpuProbeAtMs) < 60_000L) {
                return cachedGpuProbe;
            }
            GpuProbe probe = detectGpuViaNvidiaSmi();
            cachedGpuProbe = probe;
            cachedGpuProbeAtMs = System.currentTimeMillis();
            return probe;
        }
    }

    private static GpuProbe detectGpuViaNvidiaSmi() {
        GpuProbe probe = new GpuProbe();
        Process p = null;
        try {
            ProcessBuilder pb = new ProcessBuilder(
                    "nvidia-smi",
                    "--query-gpu=name,memory.total",
                    "--format=csv,noheader,nounits");
            pb.redirectErrorStream(true);
            p = pb.start();
            boolean finished = p.waitFor(8, TimeUnit.SECONDS);
            if (!finished) {
                p.destroyForcibly();
                return probe;
            }
            String line;
            try (BufferedReader br = new BufferedReader(
                    new InputStreamReader(p.getInputStream(), Charset.defaultCharset()))) {
                line = br.readLine();
            }
            if (line == null || line.trim().isEmpty()) {
                return probe;
            }
            // e.g. "NVIDIA GeForce RTX 4060 Laptop GPU, 8188"
            String[] parts = line.split(",", 2);
            if (parts.length >= 1) {
                probe.name = parts[0].trim();
                probe.found = StringUtils.isNotEmpty(probe.name)
                        && !probe.name.toLowerCase(Locale.ROOT).contains("failed");
            }
            if (parts.length >= 2) {
                String mb = parts[1].trim().replaceAll("[^0-9.]", "");
                if (!mb.isEmpty()) {
                    probe.vramMb = (int) Math.round(Double.parseDouble(mb));
                }
            }
        } catch (Exception e) {
            log.debug("nvidia-smi probe failed: {}", e.toString());
        } finally {
            if (p != null && p.isAlive()) {
                p.destroyForcibly();
            }
        }
        return probe;
    }

    private static final class GpuProbe {
        boolean found;
        String name = "";
        int vramMb;
    }

    private static final class StreetCapability {
        boolean available;
        String reason;
        String gpuName = "";
        int vramMb;
    }

    @Override
    public SplatJobStatusVo cancel(Long photoId) {
        Long sourceId = resolveSourceVideoId(photoId);
        BizSplatJob job = latestJob(sourceId);
        if (job == null) {
            return status(sourceId);
        }
        if (STATUS_READY.equals(job.getStatus()) || STATUS_FAILED.equals(job.getStatus())
                || STATUS_CANCELLED.equals(job.getStatus())) {
            return toVo(job, true);
        }
        try {
            if (sourceId != null && sourceId.equals(currentPhotoId) && currentProcess != null) {
                currentProcess.destroy();
            }
        } catch (Exception e) {
            log.warn("destroy splat process failed: {}", e.getMessage());
        }
        job.setStatus(STATUS_CANCELLED);
        job.setStep("cancelled");
        job.setMessage("已取消");
        job.setFinishTime(new Date());
        job.setUpdateTime(new Date());
        splatJobMapper.updateById(job);
        // 正在跑的任务由 runPipeline finally 清理；仅排队未启动时在此清盘
        if (currentPhotoId == null || !sourceId.equals(currentPhotoId)) {
            cleanupJobArtifacts(job, false);
        }
        return toVo(job, true);
    }

    @Override
    public boolean deleteResult(Long photoId) {
        Long sourceId = resolveSourceVideoId(photoId);
        BizSplatJob job = latestJob(sourceId);
        File dir = resolveJobDir(sourceId);
        boolean ok = true;
        if (dir.isDirectory()) {
            ok = deleteRecursive(dir);
        }
        if (job != null) {
            splatJobMapper.deleteById(job.getJobId());
        }
        // 同步删除相册内的 3D 条目（含外部导入的无源视频条目）
        try {
            BizPhoto albumPly = findAlbumSplatPhoto(sourceId);
            if (albumPly == null) {
                BizPhoto self = photoService.getById(photoId);
                if (self != null && self.getFileType() != null && self.getFileType() == FILE_TYPE_SPLAT) {
                    albumPly = self;
                }
            }
            if (albumPly != null) {
                Long albumId = albumPly.getAlbumId();
                deleteAlbumPhotoFile(albumPly);
                photoService.removeById(albumPly.getPhotoId());
                if (albumId != null) {
                    albumService.refreshAlbumStats(albumId);
                }
            }
        } catch (Exception e) {
            log.warn("delete album splat photo failed sourceId={}: {}", sourceId, e.getMessage());
            ok = false;
        }
        return ok;
    }

    @Override
    public File resolvePlyFile(Long photoId) {
        Long sourceId = resolveSourceVideoId(photoId);
        // 1) 相册入库的 PLY
        BizPhoto albumPly = findAlbumSplatPhoto(sourceId);
        if (albumPly != null && StringUtils.isNotEmpty(albumPly.getFilePath())) {
            File f = new File(albumPly.getFilePath());
            if (f.isFile() && f.length() > 0) {
                return f;
            }
        }
        // 若传入的就是 3D 条目本身
        BizPhoto self = photoService.getById(photoId);
        if (self != null && self.getFileType() != null && self.getFileType() == FILE_TYPE_SPLAT
                && StringUtils.isNotEmpty(self.getFilePath())) {
            File f = new File(self.getFilePath());
            if (f.isFile() && f.length() > 0) {
                return f;
            }
        }
        // 2) 任务缓存
        BizSplatJob job = latestJob(sourceId);
        if (job != null && StringUtils.isNotEmpty(job.getJobDir()) && StringUtils.isNotEmpty(job.getPlyRel())) {
            File f = new File(job.getJobDir(), job.getPlyRel());
            if (f.isFile()) {
                return f;
            }
        }
        return jobPlyFile(sourceId);
    }

    @Override
    public File resolveCoverFile(Long photoId) {
        Long sourceId = resolveSourceVideoId(photoId);
        BizSplatJob job = latestJob(sourceId);
        if (job != null && StringUtils.isNotEmpty(job.getJobDir()) && StringUtils.isNotEmpty(job.getCoverRel())) {
            File f = new File(job.getJobDir(), job.getCoverRel());
            if (f.isFile()) {
                return f;
            }
        }
        File cover = new File(resolveJobDir(sourceId), "cover.jpg");
        return cover.isFile() ? cover : null;
    }

    private void runPipeline(Long jobId, Long photoId, File video, java.util.List<File> extraVideos,
                             java.util.List<Long> extraPhotoIds,
                             File script, AlbumProperties.SplatConfig cfg,
                             String quality, String inputType, String reconstructMode) {
        final boolean streetMode = "street".equals(normalizeReconstructMode(reconstructMode));
        BizSplatJob job = splatJobMapper.selectById(jobId);
        if (job == null) {
            semaphore().release();
            return;
        }
        Date now = new Date();
        job.setStatus(STATUS_RUNNING);
        job.setStep("starting");
        job.setMessage("正在启动本机管线");
        job.setStartTime(now);
        job.setUpdateTime(now);
        splatJobMapper.updateById(job);

        File jobDir = new File(job.getJobDir());
        if (!jobDir.exists() && !jobDir.mkdirs()) {
            fail(job, "无法创建任务目录: " + jobDir.getAbsolutePath());
            semaphore().release();
            return;
        }

        Process process = null;
        boolean keepPly = false;
        try {
            writeVideosMetaJson(jobDir, photoId, video, extraPhotoIds);
            String ffmpeg = StringUtils.isNotEmpty(albumProperties.getFfmpegPath())
                    ? albumProperties.getFfmpegPath()
                    : ExternalMediaTools.ffmpeg();
            String ffprobe = StringUtils.isNotEmpty(albumProperties.getFfprobePath())
                    ? albumProperties.getFfprobePath()
                    : ExternalMediaTools.ffprobe();

            ProcessBuilder pb;
            String scriptPath = script.getAbsolutePath().toLowerCase(Locale.ROOT);
            if (scriptPath.endsWith(".ps1")) {
                java.util.List<String> cmd = new java.util.ArrayList<String>();
                cmd.add("powershell.exe");
                cmd.add("-NoProfile");
                cmd.add("-ExecutionPolicy");
                cmd.add("Bypass");
                cmd.add("-File");
                cmd.add(script.getAbsolutePath());
                cmd.add("-JobDir");
                cmd.add(jobDir.getAbsolutePath());
                cmd.add("-VideoPath");
                cmd.add(video.getAbsolutePath());
                cmd.add("-PhotoId");
                cmd.add(String.valueOf(photoId));
                cmd.add("-Ffmpeg");
                cmd.add(ffmpeg);
                cmd.add("-Ffprobe");
                cmd.add(ffprobe);
                cmd.add("-Quality");
                cmd.add(StringUtils.isNotEmpty(quality) ? quality : "balanced");
                if (streetMode) {
                    // 长街景：只传 VGGT 相关参数，不碰传统 COLMAP/Brush 逻辑
                    if (StringUtils.isNotEmpty(cfg.getVggtRoot())) {
                        cmd.add("-VggtRoot");
                        cmd.add(cfg.getVggtRoot().trim());
                    }
                    if (StringUtils.isNotEmpty(cfg.getVggtPython())) {
                        cmd.add("-VggtPython");
                        cmd.add(cfg.getVggtPython().trim());
                    }
                    if (StringUtils.isNotEmpty(cfg.getVggtConfig())) {
                        cmd.add("-VggtConfig");
                        cmd.add(cfg.getVggtConfig().trim());
                    }
                    log.info("splat street mode photoId={} script={}", photoId, script.getAbsolutePath());
                } else {
                    cmd.add("-Colmap");
                    cmd.add(cfg.getColmapPath());
                    cmd.add("-Brush");
                    cmd.add(cfg.getBrushPath());
                    // 传 1/0，避免 PowerShell [bool] 无法把字符串 "true" 转型
                    cmd.add("-AutoAdapt");
                    cmd.add(cfg.isAutoAdapt() ? "1" : "0");
                    String device = StringUtils.isNotEmpty(cfg.getColmapDevice()) ? cfg.getColmapDevice().trim() : "auto";
                    cmd.add("-ColmapDevice");
                    cmd.add(device);
                    // 0 表示交给脚本按显卡自动填；非 0 为手动覆盖
                    cmd.add("-TargetFrames");
                    cmd.add(String.valueOf(Math.max(0, cfg.getTargetFrames())));
                    cmd.add("-FrameMaxSide");
                    cmd.add(String.valueOf(Math.max(0, cfg.getFrameMaxSide())));
                    cmd.add("-MaxSplats");
                    cmd.add(String.valueOf(Math.max(0, cfg.getMaxSplats())));
                    cmd.add("-TotalSteps");
                    cmd.add(String.valueOf(Math.max(0, cfg.getTotalSteps())));
                    cmd.add("-MaxResolution");
                    cmd.add(String.valueOf(Math.max(0, cfg.getMaxResolution())));
                    cmd.add("-InputType");
                    cmd.add(StringUtils.isNotEmpty(inputType) ? inputType : "auto");
                    cmd.add("-BrushRetry");
                    cmd.add("1");
                    if (extraVideos != null && !extraVideos.isEmpty()) {
                        StringBuilder sb = new StringBuilder();
                        for (File f : extraVideos) {
                            if (f == null || !f.isFile()) {
                                continue;
                            }
                            if (sb.length() > 0) {
                                sb.append('|');
                            }
                            sb.append(f.getAbsolutePath());
                        }
                        if (sb.length() > 0) {
                            cmd.add("-ExtraVideos");
                            cmd.add(sb.toString());
                        }
                    }
                    // 空参数会导致部分环境下 PowerShell 直接异常退出，勿传空串
                    if (StringUtils.isNotEmpty(cfg.getBrushExtraArgs())) {
                        cmd.add("-BrushExtraArgs");
                        cmd.add(cfg.getBrushExtraArgs().trim());
                    }
                    String imuDir = resolveImuDir(photoId);
                    if (StringUtils.isNotEmpty(imuDir)) {
                        cmd.add("-ImuDir");
                        cmd.add(imuDir);
                        log.info("splat with IMU dir photoId={} imuDir={}", photoId, imuDir);
                    }
                }
                pb = new ProcessBuilder(cmd);
            } else {
                pb = new ProcessBuilder(
                        "cmd.exe", "/c",
                        script.getAbsolutePath(),
                        jobDir.getAbsolutePath(),
                        video.getAbsolutePath(),
                        String.valueOf(photoId)
                );
            }
            pb.directory(script.getParentFile());
            pb.redirectErrorStream(true);
            process = pb.start();
            currentProcess = process;
            currentPhotoId = photoId;
            splatJobMapper.updateById(job);

            final Process proc = process;
            Thread gobbler = new Thread(() -> drainProcessOutput(proc, jobId), "splat-out-" + jobId);
            gobbler.setDaemon(true);
            gobbler.start();

            long timeoutMs = Math.max(1L, cfg.getTimeoutHours()) * 3600L * 1000L;
            boolean finished = process.waitFor(timeoutMs, TimeUnit.MILLISECONDS);
            if (!finished) {
                process.destroyForcibly();
                fail(job, "重建超时（>" + cfg.getTimeoutHours() + " 小时）");
                return;
            }
            int code = process.exitValue();
            refreshFromStatusJson(job);
            job = splatJobMapper.selectById(jobId);
            if (job == null) {
                return;
            }
            if (STATUS_CANCELLED.equals(job.getStatus())) {
                return;
            }
            File ply = findPlyInJobDir(jobDir);
            if (code == 0 && ply != null && ply.isFile() && ply.length() > 0) {
                job.setStatus(STATUS_READY);
                job.setStep("done");
                job.setMessage("重建完成");
                job.setPlyRel("point_cloud.ply");
                job.setCoverRel(null);
                job.setFinishTime(new Date());
                job.setUpdateTime(new Date());
                splatJobMapper.updateById(job);
                keepPly = true;
            } else if (!STATUS_FAILED.equals(job.getStatus())) {
                String msg = job.getMessage();
                String step = job.getStep();
                boolean vague = StringUtils.isEmpty(msg)
                        || "正在启动本机管线".equals(msg)
                        || "COLMAP 位姿估计中".equals(msg)
                        || (msg != null && msg.startsWith("正在抽帧"))
                        || "starting".equals(step)
                        || "colmap".equals(step)
                        || STATUS_RUNNING.equals(job.getStatus());
                if (vague) {
                    msg = "管线异常退出 code=" + code
                            + (StringUtils.isNotEmpty(step) ? (" step=" + step) : "");
                }
                fail(job, msg);
            }
        } catch (Exception e) {
            log.error("splat pipeline error photoId={}", photoId, e);
            fail(job, "启动/执行失败: " + e.getMessage());
        } finally {
            try {
                // 成功只留 point_cloud.ply；失败/取消/异常清掉全部中间产物
                if (job != null) {
                    cleanupJobArtifacts(job, keepPly);
                } else {
                    wipeJobDir(jobDir);
                }
            } catch (Exception e) {
                log.warn("cleanup splat job dir failed photoId={}: {}", photoId, e.getMessage());
            }
            // 成功后复制到相册 upload 目录并写入 biz_photo
            if (keepPly && job != null && STATUS_READY.equals(job.getStatus())) {
                try {
                    File ply = findPlyInJobDir(new File(job.getJobDir()));
                    BizPhoto published = publishPlyToAlbum(photoId, ply, job.getCreateBy());
                    if (published != null) {
                        job.setMessage("重建完成，已写入相册");
                        job.setUpdateTime(new Date());
                        splatJobMapper.updateById(job);
                    }
                } catch (Exception e) {
                    log.error("publish ply to album failed photoId={}", photoId, e);
                    job.setMessage(truncate("重建完成，但写入相册失败: " + e.getMessage(), 480));
                    job.setUpdateTime(new Date());
                    splatJobMapper.updateById(job);
                }
            }
            if (currentPhotoId != null && currentPhotoId.equals(photoId)) {
                currentProcess = null;
                currentPhotoId = null;
            }
            semaphore().release();
        }
    }

    private void drainProcessOutput(Process process, Long jobId) {
        Charset cs = Charset.forName("GBK");
        File logFile = null;
        BizSplatJob seed = splatJobMapper.selectById(jobId);
        if (seed != null && StringUtils.isNotEmpty(seed.getJobDir())) {
            logFile = new File(seed.getJobDir(), "job.log");
        }
        long lastDbTouch = 0L;
        try (BufferedReader reader = new BufferedReader(new InputStreamReader(process.getInputStream(), cs))) {
            String line;
            while ((line = reader.readLine()) != null) {
                if (line.length() > 500) {
                    line = line.substring(0, 500);
                }
                log.info("[splat-{}] {}", jobId, line);
                appendJobLogLine(logFile, line);
                boolean interesting = line.contains("[STEP]") || line.contains("[PROGRESS]")
                        || line.contains("[STATUS]") || line.contains("[WARN]");
                long now = System.currentTimeMillis();
                // STEP 立即刷库；其它行最多约 1.5s 刷一次，避免打爆 DB
                if (interesting || now - lastDbTouch > 1500L) {
                    lastDbTouch = now;
                    BizSplatJob job = splatJobMapper.selectById(jobId);
                    if (job == null) {
                        continue;
                    }
                    if (STATUS_RUNNING.equals(job.getStatus()) || STATUS_PENDING.equals(job.getStatus())) {
                        if (STATUS_PENDING.equals(job.getStatus())) {
                            job.setStatus(STATUS_RUNNING);
                        }
                        if (line.contains("[STEP]") || line.contains("[STATUS]")) {
                            job.setMessage(truncate(line.trim(), 480));
                        }
                        refreshFromStatusJson(job);
                        job.setUpdateTime(new Date());
                        splatJobMapper.updateById(job);
                    }
                }
            }
        } catch (Exception e) {
            log.debug("splat output drain ended: {}", e.getMessage());
        }
    }

    private static void appendJobLogLine(File logFile, String line) {
        if (logFile == null || line == null) {
            return;
        }
        try {
            File parent = logFile.getParentFile();
            if (parent != null && !parent.exists()) {
                parent.mkdirs();
            }
            String ts = new SimpleDateFormat("HH:mm:ss").format(new Date());
            String row = "[" + ts + "] " + line + System.lineSeparator();
            Files.write(logFile.toPath(), row.getBytes(StandardCharsets.UTF_8),
                    StandardOpenOption.CREATE, StandardOpenOption.APPEND);
        } catch (Exception ignore) {
            /* ignore */
        }
    }

    /** 读取 job.log 尾部（最多 maxBytes / 约 250 行） */
    private static String readJobLogTail(File jobDir, int maxBytes) {
        if (jobDir == null || !jobDir.isDirectory()) {
            return null;
        }
        File logFile = new File(jobDir, "job.log");
        if (!logFile.isFile() || logFile.length() <= 0) {
            return null;
        }
        int limit = Math.max(4096, maxBytes);
        try (RandomAccessFile raf = new RandomAccessFile(logFile, "r")) {
            long len = raf.length();
            long start = Math.max(0L, len - limit);
            raf.seek(start);
            byte[] buf = new byte[(int) (len - start)];
            raf.readFully(buf);
            String text = new String(buf, StandardCharsets.UTF_8);
            if (start > 0) {
                int nl = text.indexOf('\n');
                if (nl >= 0 && nl + 1 < text.length()) {
                    text = text.substring(nl + 1);
                }
            }
            // 限制行数，避免前端卡顿
            String[] lines = text.split("\\R");
            if (lines.length > 250) {
                StringBuilder sb = new StringBuilder();
                for (int i = lines.length - 250; i < lines.length; i++) {
                    if (sb.length() > 0) {
                        sb.append('\n');
                    }
                    sb.append(lines[i]);
                }
                return sb.toString();
            }
            return text.trim().isEmpty() ? null : text;
        } catch (Exception e) {
            return null;
        }
    }

    private void refreshFromStatusJson(BizSplatJob job) {
        if (job == null || StringUtils.isEmpty(job.getJobDir())) {
            return;
        }
        File statusFile = new File(job.getJobDir(), "status.json");
        if (!statusFile.isFile()) {
            return;
        }
        try {
            byte[] bytes = Files.readAllBytes(statusFile.toPath());
            JsonNode root = JSON.readTree(bytes);
            if (root.hasNonNull("status")) {
                String s = root.get("status").asText();
                if (STATUS_RUNNING.equals(job.getStatus()) || STATUS_PENDING.equals(job.getStatus())) {
                    if (STATUS_FAILED.equals(s) || STATUS_READY.equals(s) || STATUS_RUNNING.equals(s)) {
                        job.setStatus(s);
                    }
                }
            }
            if (root.hasNonNull("step")) {
                job.setStep(root.get("step").asText());
            }
            if (root.hasNonNull("message")) {
                job.setMessage(root.get("message").asText());
            } else if (root.hasNonNull("error")) {
                job.setMessage(root.get("error").asText());
            }
            if (root.has("frameCount") && root.get("frameCount").canConvertToInt()) {
                job.setFrameCount(root.get("frameCount").asInt());
            }
            // 扩展字段暂存 message 旁：写入 job.remark 不合适；由 toVo 再读一次 status.json
            job.setUpdateTime(new Date());
            splatJobMapper.updateById(job);
        } catch (Exception e) {
            log.debug("read status.json failed: {}", e.getMessage());
        }
    }

    private static final String[][] SPLAT_PHASES = {
            {"analyze", "素材分析"},
            {"frames", "画面准备"},
            {"features", "特征提取"},
            {"match", "图像匹配"},
            {"sfm", "相机重建"},
            {"train", "Splat 训练"},
            {"publish", "结果发布"}
    };
    private static final int SPLAT_LOG_MAX = 500;

    private void fillStatusExtras(SplatJobStatusVo vo, BizSplatJob job) {
        if (vo == null || job == null || StringUtils.isEmpty(job.getJobDir())) {
            return;
        }
        File jobDir = new File(job.getJobDir());
        File statusFile = new File(jobDir, "status.json");
        if (statusFile.isFile()) {
            try {
                JsonNode root = JSON.readTree(Files.readAllBytes(statusFile.toPath()));
                if (root.has("registeredImages") && root.get("registeredImages").canConvertToInt()) {
                    vo.setRegisteredImages(root.get("registeredImages").asInt());
                }
                if (root.has("videoCount") && root.get("videoCount").canConvertToInt()) {
                    vo.setVideoCount(root.get("videoCount").asInt());
                }
                if (root.hasNonNull("quality")) {
                    vo.setQuality(root.get("quality").asText());
                }
                if (root.hasNonNull("reconstructMode")) {
                    vo.setReconstructMode(root.get("reconstructMode").asText());
                }
                if (vo.getFrameCount() == null && root.has("frameCount") && root.get("frameCount").canConvertToInt()) {
                    vo.setFrameCount(root.get("frameCount").asInt());
                }
                if (root.has("metricScaled") && root.get("metricScaled").isBoolean()) {
                    vo.setMetricScaled(root.get("metricScaled").asBoolean());
                }
                if (root.has("metricScale") && root.get("metricScale").isNumber()) {
                    vo.setMetricScale(root.get("metricScale").asDouble());
                }
                if (root.has("progress") && root.get("progress").canConvertToInt()) {
                    int p = root.get("progress").asInt();
                    vo.setProgress(Math.max(0, Math.min(100, p)));
                }
                if (root.has("points3d") && root.get("points3d").canConvertToInt()) {
                    vo.setPoints3d(root.get("points3d").asInt());
                }
                if (root.has("splatCount") && root.get("splatCount").canConvertToLong()) {
                    vo.setSplatCount(root.get("splatCount").asLong());
                }
                if (root.has("plyBytes") && root.get("plyBytes").canConvertToLong()) {
                    vo.setPlySizeBytes(root.get("plyBytes").asLong());
                }
            } catch (Exception e) {
                log.debug("fillStatusExtras failed: {}", e.getMessage());
            }
        }
        try {
            fillLogFields(vo, jobDir);
        } catch (Exception e) {
            log.debug("read job.log failed: {}", e.getMessage());
        }
        if (vo.getProgress() == null) {
            vo.setProgress(estimateProgressByStep(vo.getStatus(), vo.getStep()));
        }
        fillPhaseFields(vo);
        fillElapsed(vo, job);
        fillPlyStats(vo, job);
    }

    private void fillLogFields(SplatJobStatusVo vo, File jobDir) {
        String tail = readJobLogTail(jobDir, 160 * 1024);
        if (StringUtils.isEmpty(tail)) {
            return;
        }
        vo.setLogTail(tail);
        String[] rawLines = tail.split("\\R");
        java.util.List<SplatJobStatusVo.SplatLogLineVo> all = new java.util.ArrayList<SplatJobStatusVo.SplatLogLineVo>();
        for (String raw : rawLines) {
            if (raw == null || raw.trim().isEmpty()) {
                continue;
            }
            all.add(parseLogLine(raw.trim()));
        }
        int total = all.size();
        vo.setLogTotal(total);
        int from = Math.max(0, total - SPLAT_LOG_MAX);
        java.util.List<SplatJobStatusVo.SplatLogLineVo> shown =
                new java.util.ArrayList<SplatJobStatusVo.SplatLogLineVo>(all.subList(from, total));
        vo.setLogs(shown);
        vo.setLogShown(shown.size());
    }

    private static SplatJobStatusVo.SplatLogLineVo parseLogLine(String raw) {
        SplatJobStatusVo.SplatLogLineVo line = new SplatJobStatusVo.SplatLogLineVo();
        String rest = raw;
        // [HH:mm:ss] ...
        if (rest.length() >= 10 && rest.charAt(0) == '[' && rest.charAt(9) == ']') {
            line.setTime(rest.substring(1, 9));
            rest = rest.substring(10).trim();
        } else {
            line.setTime("");
        }
        String tag = classifyLogTag(rest);
        line.setTag(tag);
        line.setMessage(rest);
        return line;
    }

    private static String classifyLogTag(String msg) {
        if (msg == null) {
            return "SYSTEM";
        }
        String m = msg.toLowerCase(Locale.ROOT);
        if (m.contains("[brush]") || m.contains("brush ") || m.contains("brush_") || m.contains("splat")
                || m.contains("training") || m.contains("total-steps") || m.contains("max-splats")) {
            return "BRUSH";
        }
        if (m.contains("colmap") || m.contains("feature_extractor") || m.contains("matcher")
                || m.contains("mapper") || m.contains("sparse") || m.contains("registered")) {
            return "COLMAP";
        }
        if (m.contains("ffmpeg") || m.contains("extract") || m.contains("抽帧") || m.contains("pano")
                || m.contains("frame")) {
            return "FFMPEG";
        }
        if (m.contains("gps") || m.contains("定尺") || m.contains("haversine")) {
            return "GPS";
        }
        if (m.contains("[warn]") || m.contains("failed") || m.contains("失败") || m.contains("error")) {
            return "WARN";
        }
        if (m.contains("[step]") || m.contains("[status]") || m.contains("[progress]")) {
            return "SYSTEM";
        }
        return "SYSTEM";
    }

    private void fillPhaseFields(SplatJobStatusVo vo) {
        String phaseId = resolvePhaseId(vo.getStatus(), vo.getStep(), vo.getProgress(), vo.getLogTail());
        vo.setPhaseId(phaseId);
        String label = phaseLabelOf(phaseId);
        if (STATUS_READY.equals(vo.getStatus())) {
            label = "已完成";
        } else if (STATUS_FAILED.equals(vo.getStatus())) {
            label = "失败";
        } else if (STATUS_CANCELLED.equals(vo.getStatus())) {
            label = "已取消";
        } else if (STATUS_PENDING.equals(vo.getStatus())) {
            label = "排队中";
        }
        vo.setPhaseLabel(label);

        int activeIdx = phaseIndex(phaseId);
        boolean failed = STATUS_FAILED.equals(vo.getStatus());
        boolean ready = STATUS_READY.equals(vo.getStatus());
        java.util.List<SplatJobStatusVo.SplatPhaseVo> phases = new java.util.ArrayList<SplatJobStatusVo.SplatPhaseVo>();
        for (int i = 0; i < SPLAT_PHASES.length; i++) {
            SplatJobStatusVo.SplatPhaseVo p = new SplatJobStatusVo.SplatPhaseVo();
            p.setId(SPLAT_PHASES[i][0]);
            p.setLabel(SPLAT_PHASES[i][1]);
            if (ready) {
                p.setState("done");
            } else if (failed) {
                if (i < activeIdx) {
                    p.setState("done");
                } else if (i == activeIdx) {
                    p.setState("failed");
                } else {
                    p.setState("pending");
                }
            } else if (i < activeIdx) {
                p.setState("done");
            } else if (i == activeIdx) {
                p.setState("active");
            } else {
                p.setState("pending");
            }
            phases.add(p);
        }
        vo.setPhases(phases);
    }

    private static String phaseLabelOf(String phaseId) {
        for (String[] p : SPLAT_PHASES) {
            if (p[0].equals(phaseId)) {
                return p[1];
            }
        }
        return "处理中";
    }

    private static int phaseIndex(String phaseId) {
        for (int i = 0; i < SPLAT_PHASES.length; i++) {
            if (SPLAT_PHASES[i][0].equals(phaseId)) {
                return i;
            }
        }
        return 0;
    }

    private static String resolvePhaseId(String status, String step, Integer progress, String logTail) {
        if (STATUS_READY.equals(status) || "done".equals(step)) {
            return "publish";
        }
        if (STATUS_PENDING.equals(status)) {
            return "analyze";
        }
        String s = step == null ? "" : step;
        if ("init".equals(s) || "gpu_adapt".equals(s) || "queued".equals(s)) {
            return "analyze";
        }
        if ("extract_frames".equals(s) || "frames_ready".equals(s) || "pano_expand".equals(s) || "pano_ready".equals(s)) {
            return "frames";
        }
        if ("brush_train".equals(s) || "brush_retry".equals(s)) {
            return "train";
        }
        if ("gps_scale".equals(s) || "colmap_ready".equals(s) || "bridge_frames".equals(s) || "colmap_retry".equals(s)) {
            return "sfm";
        }
        if ("colmap".equals(s)) {
            String log = logTail == null ? "" : logTail.toLowerCase(Locale.ROOT);
            if (log.contains("mapper")) {
                return "sfm";
            }
            if (log.contains("matcher") || log.contains("exhaustive") || log.contains("sequential")) {
                return "match";
            }
            if (log.contains("feature_extractor") || log.contains("feature")) {
                return "features";
            }
            if (progress != null) {
                if (progress >= 48) {
                    return "sfm";
                }
                if (progress >= 38) {
                    return "match";
                }
            }
            return "features";
        }
        if (progress != null) {
            if (progress >= 96) {
                return "publish";
            }
            if (progress >= 60) {
                return "train";
            }
            if (progress >= 48) {
                return "sfm";
            }
            if (progress >= 38) {
                return "match";
            }
            if (progress >= 26) {
                return "features";
            }
            if (progress >= 8) {
                return "frames";
            }
        }
        return "analyze";
    }

    private static void fillElapsed(SplatJobStatusVo vo, BizSplatJob job) {
        Date start = job.getStartTime() != null ? job.getStartTime() : job.getCreateTime();
        if (start == null) {
            return;
        }
        Date end = job.getFinishTime();
        if (end == null && (STATUS_RUNNING.equals(vo.getStatus()) || STATUS_PENDING.equals(vo.getStatus()))) {
            end = new Date();
        }
        if (end == null) {
            end = job.getUpdateTime() != null ? job.getUpdateTime() : new Date();
        }
        long ms = Math.max(0L, end.getTime() - start.getTime());
        vo.setElapsedMs(ms);
    }

    private void fillPlyStats(SplatJobStatusVo vo, BizSplatJob job) {
        File ply = resolvePlyFile(job.getPhotoId());
        if (ply == null || !ply.isFile()) {
            File fallback = new File(job.getJobDir(), "point_cloud.ply");
            if (fallback.isFile()) {
                ply = fallback;
            }
        }
        if (ply == null || !ply.isFile()) {
            return;
        }
        if (vo.getPlySizeBytes() == null) {
            vo.setPlySizeBytes(ply.length());
        }
        if (vo.getSplatCount() == null) {
            Long n = readPlyVertexCount(ply);
            if (n != null) {
                vo.setSplatCount(n);
            }
        }
    }

    private static Long readPlyVertexCount(File ply) {
        try {
            byte[] head = new byte[4096];
            try (java.io.FileInputStream in = new java.io.FileInputStream(ply)) {
                int n = in.read(head);
                if (n <= 0) {
                    return null;
                }
                String text = new String(head, 0, n, StandardCharsets.US_ASCII);
                java.util.regex.Matcher m = java.util.regex.Pattern
                        .compile("element\\s+vertex\\s+(\\d+)", java.util.regex.Pattern.CASE_INSENSITIVE)
                        .matcher(text);
                if (m.find()) {
                    return Long.parseLong(m.group(1));
                }
            }
        } catch (Exception ignore) {
            /* ignore */
        }
        return null;
    }

    private static Integer estimateProgressByStep(String status, String step) {
        if (STATUS_READY.equals(status)) {
            return 100;
        }
        if (STATUS_FAILED.equals(status) || STATUS_CANCELLED.equals(status)) {
            return null;
        }
        if (STATUS_PENDING.equals(status) || step == null) {
            return 2;
        }
        switch (step) {
            case "init":
                return 3;
            case "gpu_adapt":
                return 5;
            case "extract_frames":
                return 10;
            case "frames_ready":
                return 18;
            case "pano_expand":
                return 22;
            case "pano_ready":
                return 25;
            case "colmap":
                return 35;
            case "bridge_frames":
                return 40;
            case "colmap_retry":
                return 45;
            case "colmap_ready":
                return 55;
            case "gps_scale":
                return 58;
            case "brush_train":
                return 70;
            case "brush_retry":
                return 75;
            case "done":
                return 100;
            default:
                return STATUS_RUNNING.equals(status) ? 15 : 2;
        }
    }

    private void fail(BizSplatJob job, String message) {
        if (job == null) {
            return;
        }
        job.setStatus(STATUS_FAILED);
        job.setStep("failed");
        job.setMessage(truncate(message, 480));
        job.setFinishTime(new Date());
        job.setUpdateTime(new Date());
        splatJobMapper.updateById(job);
    }

    private SplatJobStatusVo toVo(BizSplatJob job, boolean enabled) {
        SplatJobStatusVo vo = new SplatJobStatusVo();
        vo.setEnabled(enabled);
        vo.setPhotoId(job.getPhotoId());
        vo.setJobId(job.getJobId());
        vo.setStatus(job.getStatus());
        vo.setStep(job.getStep());
        vo.setMessage(job.getMessage());
        vo.setFrameCount(job.getFrameCount());
        vo.setUpdateTime(job.getUpdateTime());
        vo.setStartTime(job.getStartTime());
        vo.setFinishTime(job.getFinishTime());
        fillStatusExtras(vo, job);
        File ply = resolvePlyFile(job.getPhotoId());
        vo.setPlyReady(ply != null && ply.isFile());
        BizPhoto albumPly = findAlbumSplatPhoto(job.getPhotoId());
        if (albumPly != null) {
            vo.setResultPhotoId(albumPly.getPhotoId());
        }
        if (STATUS_NONE.equals(job.getStatus()) || job.getStatus() == null) {
            vo.setHint("可勾选同相册其它视频作补拍；1050 Ti 建议先用「快速」");
        } else if (STATUS_RUNNING.equals(job.getStatus())) {
            vo.setHint("本机 GPU 重建中，可关闭页面稍后回来查看");
        } else if (STATUS_READY.equals(job.getStatus())) {
            vo.setHint(albumPly != null ? "已写入相册，可打开 3D 查看" : "可打开 3D 查看");
        } else if (STATUS_FAILED.equals(job.getStatus())) {
            vo.setHint("可改「快速」档、勾选补拍，或左右扫着拍增加重叠后再试");
        }
        fillImuFields(vo, job.getPhotoId());
        if (Boolean.TRUE.equals(vo.getImuReady())) {
            if (STATUS_NONE.equals(job.getStatus()) || job.getStatus() == null) {
                vo.setHint("已关联 IMU：将按陀螺仪运动选帧，提高位姿成功率");
            }
        }
        return vo;
    }

    private void fillImuFields(SplatJobStatusVo vo, Long sourceVideoId) {
        if (vo == null || sourceVideoId == null) {
            return;
        }
        BizPhoto video = photoService.getById(sourceVideoId);
        if (video == null) {
            return;
        }
        boolean ready = video.getImuReady() != null && video.getImuReady() == 1;
        String dir = video.getImuDir();
        if (!ready && StringUtils.isEmpty(dir) && StringUtils.isNotEmpty(video.getFilePath())) {
            File parent = new File(video.getFilePath()).getParentFile();
            if (parent != null && parent.isDirectory()) {
                File[] csvs = parent.listFiles((d, n) -> n != null && n.toLowerCase(Locale.ROOT).endsWith(".csv"));
                if (csvs != null && csvs.length > 0) {
                    boolean gyro = false;
                    boolean accel = false;
                    for (File c : csvs) {
                        String n = c.getName().toLowerCase(Locale.ROOT);
                        if (n.contains("gyro")) {
                            gyro = true;
                        }
                        if (n.contains("accel")) {
                            accel = true;
                        }
                    }
                    if (gyro && accel) {
                        ready = true;
                        dir = parent.getAbsolutePath();
                    }
                }
            }
        }
        vo.setImuReady(ready);
        vo.setImuDir(dir);
        vo.setImuFiles(video.getImuFiles());
    }

    /** 解析视频关联的 IMU 目录；无则返回 null */
    private String resolveImuDir(Long sourceVideoId) {
        BizPhoto video = photoService.getById(sourceVideoId);
        if (video == null) {
            return null;
        }
        if (StringUtils.isNotEmpty(video.getImuDir())) {
            File d = new File(video.getImuDir());
            if (d.isDirectory()) {
                return d.getAbsolutePath();
            }
        }
        if (StringUtils.isNotEmpty(video.getFilePath())) {
            File parent = new File(video.getFilePath()).getParentFile();
            if (parent != null && parent.isDirectory()) {
                File[] csvs = parent.listFiles((dir, n) -> n != null && n.toLowerCase(Locale.ROOT).endsWith(".csv"));
                if (csvs != null) {
                    boolean gyro = false;
                    boolean accel = false;
                    for (File c : csvs) {
                        String n = c.getName().toLowerCase(Locale.ROOT);
                        if (n.contains("gyro")) {
                            gyro = true;
                        }
                        if (n.contains("accel")) {
                            accel = true;
                        }
                    }
                    if (gyro && accel) {
                        return parent.getAbsolutePath();
                    }
                }
            }
        }
        return null;
    }

    /**
     * 3D 条目用 sourcePhotoId 回指源视频；否则原样返回。
     */
    private Long resolveSourceVideoId(Long photoId) {
        if (photoId == null) {
            return null;
        }
        BizPhoto p = photoService.getById(photoId);
        if (p != null && p.getFileType() != null && p.getFileType() == FILE_TYPE_SPLAT
                && p.getSourcePhotoId() != null) {
            return p.getSourcePhotoId();
        }
        return photoId;
    }

    private BizPhoto findAlbumSplatPhoto(Long sourceVideoId) {
        if (sourceVideoId == null) {
            return null;
        }
        return photoService.getOne(new LambdaQueryWrapper<BizPhoto>()
                .eq(BizPhoto::getSourcePhotoId, sourceVideoId)
                .eq(BizPhoto::getFileType, FILE_TYPE_SPLAT)
                .eq(BizPhoto::getOriginType, ORIGIN_SPLAT_3D)
                .eq(BizPhoto::getDeleted, AlbumDeleted.NORMAL)
                .orderByDesc(BizPhoto::getPhotoId)
                .last("LIMIT 1"));
    }

    /**
     * 将 PLY 复制到相册 upload 目录，并新增/更新 biz_photo（fileType=3）。
     */
    private BizPhoto publishPlyToAlbum(Long sourceVideoId, File ply, String operator) throws Exception {
        if (sourceVideoId == null || ply == null || !ply.isFile() || ply.length() <= 0) {
            return null;
        }
        BizPhoto source = photoService.getById(sourceVideoId);
        if (source == null || source.getAlbumId() == null) {
            throw new IllegalStateException("源视频不存在或未归属相册");
        }
        String uploadRoot = albumProperties.getUploadPath();
        if (StringUtils.isEmpty(uploadRoot)) {
            uploadRoot = "D:/uploadPath/album/upload";
        }
        String datePath = new SimpleDateFormat("yyyy/MM/dd").format(new Date());
        File dir = new File(uploadRoot, datePath);
        if (!dir.exists() && !dir.mkdirs()) {
            throw new IllegalStateException("无法创建相册目录: " + dir.getAbsolutePath());
        }

        String baseName = source.getFileName();
        if (StringUtils.isEmpty(baseName)) {
            baseName = "video_" + sourceVideoId;
        }
        int dot = baseName.lastIndexOf('.');
        if (dot > 0) {
            baseName = baseName.substring(0, dot);
        }
        String savedName = System.currentTimeMillis() + "_"
                + PhotoFieldUtils.safeFileName(baseName + "_3d.ply", 140);
        File dest = new File(dir, savedName);
        Files.copy(ply.toPath(), dest.toPath(), StandardCopyOption.REPLACE_EXISTING);

        String md5 = md5Hex(dest);
        String fileUrl = "/album/files/upload/" + datePath + "/" + savedName;
        String thumbUrl = source.getThumbUrl();
        Date now = new Date();

        BizPhoto existing = findAlbumSplatPhoto(sourceVideoId);
        if (existing != null) {
            File oldFile = StringUtils.isNotEmpty(existing.getFilePath())
                    ? new File(existing.getFilePath()) : null;
            existing.setFileName(PhotoFieldUtils.safeFileName(baseName + "_3d.ply", 160));
            existing.setFilePath(dest.getAbsolutePath());
            existing.setFileUrl(fileUrl);
            existing.setThumbUrl(thumbUrl);
            existing.setFileSize(dest.length());
            existing.setFileType(FILE_TYPE_SPLAT);
            existing.setOriginType(ORIGIN_SPLAT_3D);
            existing.setSourcePhotoId(sourceVideoId);
            existing.setAlbumId(source.getAlbumId());
            existing.setMd5(md5);
            existing.setShootTime(source.getShootTime());
            existing.setLatitude(source.getLatitude());
            existing.setLongitude(source.getLongitude());
            existing.setAddress(source.getAddress());
            existing.setProvince(source.getProvince());
            existing.setCity(source.getCity());
            existing.setDistrict(source.getDistrict());
            existing.setDeleted(AlbumDeleted.NORMAL);
            existing.setUpdateBy(operator);
            existing.setUpdateTime(now);
            existing.setRemark("由视频重建的本地 3D 高斯");
            PhotoFieldUtils.clamp(existing);
            photoService.updateById(existing);
            if (oldFile != null && oldFile.isFile()) {
                try {
                    if (!oldFile.getCanonicalFile().equals(dest.getCanonicalFile())) {
                        oldFile.delete();
                    }
                } catch (Exception ignore) {
                    /* ignore */
                }
            }
            albumService.refreshAlbumStats(source.getAlbumId());
            log.info("updated album splat photoId={} from video {}", existing.getPhotoId(), sourceVideoId);
            return existing;
        }

        BizPhoto photo = new BizPhoto();
        photo.setAlbumId(source.getAlbumId());
        photo.setFileName(PhotoFieldUtils.safeFileName(baseName + "_3d.ply", 160));
        photo.setFilePath(dest.getAbsolutePath());
        photo.setFileUrl(fileUrl);
        photo.setThumbUrl(thumbUrl);
        photo.setFileSize(dest.length());
        photo.setFileType(FILE_TYPE_SPLAT);
        photo.setOriginType(ORIGIN_SPLAT_3D);
        photo.setSourcePhotoId(sourceVideoId);
        photo.setMd5(md5);
        photo.setShootTime(source.getShootTime());
        photo.setLatitude(source.getLatitude());
        photo.setLongitude(source.getLongitude());
        photo.setAddress(source.getAddress());
        photo.setProvince(source.getProvince());
        photo.setCity(source.getCity());
        photo.setDistrict(source.getDistrict());
        photo.setSortOrder(0);
        photo.setDeleted(AlbumDeleted.NORMAL);
        photo.setCreateBy(operator);
        photo.setCreateTime(now);
        photo.setUpdateTime(now);
        photo.setRemark("由视频重建的本地 3D 高斯");
        PhotoFieldUtils.clamp(photo);
        photoService.save(photo);
        albumService.refreshAlbumStats(source.getAlbumId());
        log.info("published album splat photoId={} from video {}", photo.getPhotoId(), sourceVideoId);
        return photo;
    }

    private void deleteAlbumPhotoFile(BizPhoto photo) {
        if (photo == null || StringUtils.isEmpty(photo.getFilePath())) {
            return;
        }
        try {
            File f = new File(photo.getFilePath());
            if (f.isFile()) {
                f.delete();
            }
        } catch (Exception e) {
            log.warn("delete album ply file failed: {}", e.getMessage());
        }
    }

    private static String md5Hex(File file) throws Exception {
        MessageDigest md = MessageDigest.getInstance("MD5");
        byte[] buf = new byte[8192];
        try (java.io.InputStream in = Files.newInputStream(file.toPath())) {
            int n;
            while ((n = in.read(buf)) > 0) {
                md.update(buf, 0, n);
            }
        }
        byte[] dig = md.digest();
        StringBuilder sb = new StringBuilder(dig.length * 2);
        for (byte b : dig) {
            sb.append(String.format("%02x", b));
        }
        return sb.toString();
    }

    private BizSplatJob latestJob(Long photoId) {
        return splatJobMapper.selectOne(new LambdaQueryWrapper<BizSplatJob>()
                .eq(BizSplatJob::getPhotoId, photoId)
                .orderByDesc(BizSplatJob::getJobId)
                .last("LIMIT 1"));
    }

    private File resolveJobDir(Long photoId) {
        String root = albumProperties.getSplatPath();
        if (StringUtils.isEmpty(root)) {
            root = "D:/uploadPath/album/cache/splat";
        }
        return new File(new File(root, "jobs"), String.valueOf(photoId));
    }

    private File jobPlyFile(Long photoId) {
        return findPlyInJobDir(resolveJobDir(photoId));
    }

    /**
     * 优先任务根目录 point_cloud.ply（清理后形态），兼容旧路径 brush_export/。
     */
    private static File findPlyInJobDir(File jobDir) {
        if (jobDir == null) {
            return null;
        }
        File rootPly = new File(jobDir, "point_cloud.ply");
        if (rootPly.isFile() && rootPly.length() > 0) {
            return rootPly;
        }
        File nested = new File(jobDir, "brush_export/point_cloud.ply");
        if (nested.isFile() && nested.length() > 0) {
            return nested;
        }
        return null;
    }

    /**
     * 管线结束后清理：keepPly=true 时只保留 point_cloud.ply；否则清空任务目录。
     */
    private void cleanupJobArtifacts(BizSplatJob job, boolean keepPly) {
        if (job == null || StringUtils.isEmpty(job.getJobDir())) {
            return;
        }
        File jobDir = new File(job.getJobDir());
        if (!jobDir.exists()) {
            return;
        }
        if (!keepPly) {
            // 失败也保留 status.json / job.log / cover，便于前端看失败原因与排查 Brush/COLMAP
            File[] failKeep = jobDir.listFiles();
            if (failKeep != null) {
                for (File c : failKeep) {
                    String name = c.getName();
                    if ("status.json".equalsIgnoreCase(name)
                            || "job.log".equalsIgnoreCase(name)
                            || "cover.jpg".equalsIgnoreCase(name)
                            || "gpu_profile.txt".equalsIgnoreCase(name)) {
                        continue;
                    }
                    deleteRecursive(c);
                }
            }
            return;
        }
        File ply = findPlyInJobDir(jobDir);
        File finalPly = new File(jobDir, "point_cloud.ply");
        if (ply != null && ply.isFile()) {
            try {
                if (!ply.getCanonicalFile().equals(finalPly.getCanonicalFile())) {
                    Files.copy(ply.toPath(), finalPly.toPath(), java.nio.file.StandardCopyOption.REPLACE_EXISTING);
                }
            } catch (Exception e) {
                log.warn("move ply to job root failed: {}", e.getMessage());
                // 拷贝失败则尽量保留原 ply，仍尝试删中间目录
            }
        }
        File[] children = jobDir.listFiles();
        if (children != null) {
            for (File c : children) {
                String name = c.getName();
                // 保留产物与日志，供前端回看进度/日志
                if ("point_cloud.ply".equalsIgnoreCase(name)
                        || "status.json".equalsIgnoreCase(name)
                        || "job.log".equalsIgnoreCase(name)
                        || "cover.jpg".equalsIgnoreCase(name)) {
                    continue;
                }
                deleteRecursive(c);
            }
        }
        if (finalPly.isFile()) {
            job.setPlyRel("point_cloud.ply");
            job.setCoverRel(null);
            try {
                splatJobMapper.updateById(job);
            } catch (Exception ignore) {
                /* ignore */
            }
        }
    }

    private static void wipeJobDir(File jobDir) {
        if (jobDir == null || !jobDir.exists()) {
            return;
        }
        deleteRecursive(jobDir);
    }

    private static boolean deleteRecursive(File file) {
        if (file == null || !file.exists()) {
            return true;
        }
        if (file.isDirectory()) {
            File[] children = file.listFiles();
            if (children != null) {
                for (File c : children) {
                    if (!deleteRecursive(c)) {
                        return false;
                    }
                }
            }
        }
        return file.delete();
    }

    private static String nullToEmpty(String s) {
        return s == null ? "" : s;
    }

    private static String truncate(String s, int max) {
        if (s == null) {
            return null;
        }
        return s.length() <= max ? s : s.substring(0, max);
    }
}
