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

import javax.annotation.PreDestroy;
import java.io.BufferedReader;
import java.io.File;
import java.io.InputStreamReader;
import java.nio.charset.Charset;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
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
            return vo;
        }
        Long sourceId = resolveSourceVideoId(photoId);
        vo.setPhotoId(sourceId);
        BizPhoto albumPly = findAlbumSplatPhoto(sourceId);
        if (albumPly != null) {
            vo.setResultPhotoId(albumPly.getPhotoId());
        }
        BizSplatJob job = latestJob(sourceId);
        if (job == null) {
            File ply = resolvePlyFile(sourceId);
            if (ply != null && ply.isFile()) {
                vo.setStatus(STATUS_READY);
                vo.setStep("done");
                vo.setPlyReady(true);
                vo.setMessage(albumPly != null ? "已写入相册" : "已有本地 PLY 产物");
                return vo;
            }
            vo.setStatus(STATUS_NONE);
            vo.setMessage("尚未开始重建");
            return vo;
        }
        refreshFromStatusJson(job);
        SplatJobStatusVo out = toVo(job, vo.isEnabled());
        if (albumPly != null) {
            out.setResultPhotoId(albumPly.getPhotoId());
        }
        return out;
    }

    @Override
    public SplatJobStatusVo start(Long photoId, String operator) {
        AlbumProperties.SplatConfig cfg = albumProperties.getSplat();
        if (cfg == null || !cfg.isEnabled()) {
            SplatJobStatusVo vo = status(photoId);
            vo.setEnabled(false);
            vo.setMessage("本地 3D 重建未启用（album.splat.enabled=false）");
            return vo;
        }
        if (StringUtils.isEmpty(cfg.getPipelineScript())) {
            SplatJobStatusVo vo = status(photoId);
            vo.setStatus(STATUS_FAILED);
            vo.setMessage("未配置 album.splat.pipeline-script（run_pipeline.ps1）");
            return vo;
        }
        File script = new File(cfg.getPipelineScript());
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
        job.setMessage("已排队，等待本机 Worker");
        job.setJobDir(jobDirPath);
        job.setPlyRel("point_cloud.ply");
        job.setCoverRel(null);
        job.setCreateBy(operator);
        job.setCreateTime(now);
        job.setUpdateTime(now);
        splatJobMapper.insert(job);

        final Long jobId = job.getJobId();
        executor.execute(() -> runPipeline(jobId, sourceId, video, script, cfg));
        return status(sourceId);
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
        // 同步删除相册内的 3D 条目
        try {
            BizPhoto albumPly = findAlbumSplatPhoto(sourceId);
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

    private void runPipeline(Long jobId, Long photoId, File video, File script, AlbumProperties.SplatConfig cfg) {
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
                // 空参数会导致部分环境下 PowerShell 直接异常退出，勿传空串
                if (StringUtils.isNotEmpty(cfg.getBrushExtraArgs())) {
                    cmd.add("-BrushExtraArgs");
                    cmd.add(cfg.getBrushExtraArgs().trim());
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
        try (BufferedReader reader = new BufferedReader(new InputStreamReader(process.getInputStream(), cs))) {
            String line;
            while ((line = reader.readLine()) != null) {
                if (line.length() > 400) {
                    line = line.substring(0, 400);
                }
                log.info("[splat-{}] {}", jobId, line);
                if (line.contains("[STEP]")) {
                    BizSplatJob job = splatJobMapper.selectById(jobId);
                    if (job != null && STATUS_RUNNING.equals(job.getStatus())) {
                        job.setMessage(line.trim());
                        job.setUpdateTime(new Date());
                        splatJobMapper.updateById(job);
                    }
                }
            }
        } catch (Exception e) {
            log.debug("splat output drain ended: {}", e.getMessage());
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
            job.setUpdateTime(new Date());
            splatJobMapper.updateById(job);
        } catch (Exception e) {
            log.debug("read status.json failed: {}", e.getMessage());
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
        File ply = resolvePlyFile(job.getPhotoId());
        vo.setPlyReady(ply != null && ply.isFile());
        BizPhoto albumPly = findAlbumSplatPhoto(job.getPhotoId());
        if (albumPly != null) {
            vo.setResultPhotoId(albumPly.getPhotoId());
        }
        if (STATUS_NONE.equals(job.getStatus()) || job.getStatus() == null) {
            vo.setHint("选择绕物体慢走的短视频，1050 Ti 会较慢");
        } else if (STATUS_RUNNING.equals(job.getStatus())) {
            vo.setHint("本机 GPU 重建中，可关闭页面稍后回来查看");
        } else if (STATUS_READY.equals(job.getStatus())) {
            vo.setHint(albumPly != null ? "已写入相册，可打开 3D 查看" : "可打开 3D 查看");
        } else if (STATUS_FAILED.equals(job.getStatus())) {
            vo.setHint("可降低帧数/分辨率后重试，或换更稳的短视频");
        }
        return vo;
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
            wipeJobDir(jobDir);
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
                if ("point_cloud.ply".equalsIgnoreCase(c.getName())) {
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
