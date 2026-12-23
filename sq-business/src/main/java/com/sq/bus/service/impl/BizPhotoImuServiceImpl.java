package com.sq.bus.service.impl;

import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.sq.bus.domain.BizPhoto;
import com.sq.bus.service.IBizPhotoImuService;
import com.sq.bus.service.IBizPhotoService;
import com.sq.common.exception.ServiceException;
import com.sq.common.utils.StringUtils;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.stereotype.Service;
import org.springframework.web.multipart.MultipartFile;

import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.Date;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * OpenCamera Sensors 风格 IMU 侧车：gyro / accel / timestamps 等与视频同目录存放。
 */
@Service
public class BizPhotoImuServiceImpl implements IBizPhotoImuService {

    private static final Logger log = LoggerFactory.getLogger(BizPhotoImuServiceImpl.class);

    private static final Pattern STEM_STRIP = Pattern.compile(
            "(?i)(_imu_timestamps|_timestamps|gyro|accel|magnetic|magnetometer|_imu|_gyro|_accel)$");
    private static final Pattern DATE_TIME = Pattern.compile("(\\d{8}_\\d{6})");

    @Autowired
    private IBizPhotoService photoService;

    @Override
    public Map<String, Object> importImuFiles(Long albumId, MultipartFile[] files, Long photoId, String username) {
        if (albumId == null) {
            throw new ServiceException("albumId 不能为空");
        }
        if (files == null || files.length == 0) {
            throw new ServiceException("请选择 IMU 文件（csv）");
        }

        List<BizPhoto> videos = listAlbumVideos(albumId);
        if (videos.isEmpty() && photoId == null) {
            throw new ServiceException("相册内没有视频，请先导入视频");
        }

        Map<String, List<MultipartFile>> byStem = new LinkedHashMap<String, List<MultipartFile>>();
        List<String> skipped = new ArrayList<String>();
        for (MultipartFile f : files) {
            if (f == null || f.isEmpty()) {
                continue;
            }
            String original = f.getOriginalFilename();
            if (StringUtils.isEmpty(original)) {
                skipped.add("(无名文件)");
                continue;
            }
            String lower = original.toLowerCase(Locale.ROOT);
            if (!lower.endsWith(".csv")) {
                skipped.add(original + "（非 csv）");
                continue;
            }
            String stem = imuStem(baseName(original));
            if (StringUtils.isEmpty(stem)) {
                skipped.add(original + "（无法解析名称）");
                continue;
            }
            List<MultipartFile> bucket = byStem.get(stem);
            if (bucket == null) {
                bucket = new ArrayList<MultipartFile>();
                byStem.put(stem, bucket);
            }
            bucket.add(f);
        }
        if (byStem.isEmpty()) {
            throw new ServiceException("没有可导入的 csv 文件");
        }

        List<Map<String, Object>> matched = new ArrayList<Map<String, Object>>();
        List<String> unmatched = new ArrayList<String>();
        int copied = 0;

        if (photoId != null) {
            BizPhoto target = requireAlbumVideo(albumId, photoId);
            List<MultipartFile> all = new ArrayList<MultipartFile>();
            for (List<MultipartFile> bucket : byStem.values()) {
                all.addAll(bucket);
            }
            Map<String, Object> one = attachFilesToVideo(target, all, username);
            copied += ((Number) one.get("copied")).intValue();
            matched.add(one);
        } else {
            for (Map.Entry<String, List<MultipartFile>> e : byStem.entrySet()) {
                String stem = e.getKey();
                BizPhoto video = findVideoByStem(videos, stem);
                if (video == null) {
                    unmatched.add(stem);
                    continue;
                }
                Map<String, Object> one = attachFilesToVideo(video, e.getValue(), username);
                copied += ((Number) one.get("copied")).intValue();
                matched.add(one);
            }
        }

        Map<String, Object> result = new LinkedHashMap<String, Object>();
        result.put("albumId", albumId);
        result.put("matched", matched);
        result.put("unmatchedStems", unmatched);
        result.put("skipped", skipped);
        result.put("copiedFiles", copied);
        result.put("message", buildMessage(matched.size(), unmatched.size(), copied));
        return result;
    }

    @Override
    public Map<String, Object> discoverImuInAlbum(Long albumId, String username) {
        if (albumId == null) {
            throw new ServiceException("albumId 不能为空");
        }
        List<BizPhoto> videos = listAlbumVideos(albumId);
        List<Map<String, Object>> found = new ArrayList<Map<String, Object>>();
        int updated = 0;
        for (BizPhoto video : videos) {
            File parent = videoParent(video);
            if (parent == null || !parent.isDirectory()) {
                continue;
            }
            File[] csvs = parent.listFiles((dir, name) -> name != null && name.toLowerCase(Locale.ROOT).endsWith(".csv"));
            if (csvs == null || csvs.length == 0) {
                continue;
            }
            String vStem = videoStem(video.getFileName());
            List<File> related = new ArrayList<File>();
            for (File csv : csvs) {
                String stem = imuStem(baseName(csv.getName()));
                if (stemsMatch(vStem, stem) || stemsMatch(stem, vStem)) {
                    related.add(csv);
                }
            }
            if (related.isEmpty()) {
                continue;
            }
            applyImuMeta(video, parent.getAbsolutePath(), fileNames(related), username);
            photoService.updateById(video);
            updated++;
            Map<String, Object> row = new LinkedHashMap<String, Object>();
            row.put("photoId", video.getPhotoId());
            row.put("fileName", video.getFileName());
            row.put("imuDir", video.getImuDir());
            row.put("imuFiles", video.getImuFiles());
            row.put("imuReady", video.getImuReady());
            found.add(row);
        }
        Map<String, Object> result = new LinkedHashMap<String, Object>();
        result.put("albumId", albumId);
        result.put("updated", updated);
        result.put("items", found);
        result.put("message", "已扫描并回填 " + updated + " 个视频的 IMU");
        return result;
    }

    private Map<String, Object> attachFilesToVideo(BizPhoto video, List<MultipartFile> files, String username) {
        File parent = videoParent(video);
        if (parent == null) {
            throw new ServiceException("视频路径无效: " + video.getFileName());
        }
        if (!parent.exists() && !parent.mkdirs()) {
            throw new ServiceException("无法创建目录: " + parent.getAbsolutePath());
        }
        Set<String> names = new LinkedHashSet<String>();
        if (StringUtils.isNotEmpty(video.getImuFiles())) {
            names.addAll(Arrays.asList(video.getImuFiles().split(",")));
        }
        int copied = 0;
        for (MultipartFile f : files) {
            String original = f.getOriginalFilename();
            if (StringUtils.isEmpty(original)) {
                continue;
            }
            String safeName = new File(original).getName();
            File dest = new File(parent, safeName);
            try {
                Files.copy(f.getInputStream(), dest.toPath(), StandardCopyOption.REPLACE_EXISTING);
                names.add(safeName);
                copied++;
            } catch (IOException ex) {
                log.warn("copy imu failed {} -> {}: {}", safeName, dest.getAbsolutePath(), ex.getMessage());
                throw new ServiceException("写入失败: " + safeName + " — " + ex.getMessage());
            }
        }
        applyImuMeta(video, parent.getAbsolutePath(), new ArrayList<String>(names), username);
        photoService.updateById(video);

        Map<String, Object> row = new LinkedHashMap<String, Object>();
        row.put("photoId", video.getPhotoId());
        row.put("fileName", video.getFileName());
        row.put("imuDir", video.getImuDir());
        row.put("imuFiles", video.getImuFiles());
        row.put("imuReady", video.getImuReady());
        row.put("copied", copied);
        return row;
    }

    private void applyImuMeta(BizPhoto video, String dir, List<String> names, String username) {
        video.setImuDir(dir);
        video.setImuFiles(String.join(",", names));
        video.setImuReady(isImuReady(names) ? 1 : 0);
        video.setUpdateBy(username);
        video.setUpdateTime(new Date());
    }

    private static boolean isImuReady(List<String> names) {
        boolean gyro = false;
        boolean accel = false;
        for (String n : names) {
            if (n == null) {
                continue;
            }
            String lower = n.toLowerCase(Locale.ROOT);
            if (lower.contains("gyro")) {
                gyro = true;
            }
            if (lower.contains("accel")) {
                accel = true;
            }
        }
        return gyro && accel;
    }

    private List<BizPhoto> listAlbumVideos(Long albumId) {
        return photoService.list(new LambdaQueryWrapper<BizPhoto>()
                .eq(BizPhoto::getAlbumId, albumId)
                .eq(BizPhoto::getFileType, 2)
                .eq(BizPhoto::getDeleted, 0)
                .orderByDesc(BizPhoto::getPhotoId));
    }

    private BizPhoto requireAlbumVideo(Long albumId, Long photoId) {
        BizPhoto photo = photoService.getById(photoId);
        if (photo == null || photo.getDeleted() != null && photo.getDeleted() != 0) {
            throw new ServiceException("视频不存在");
        }
        if (!albumId.equals(photo.getAlbumId())) {
            throw new ServiceException("视频不属于该相册");
        }
        if (photo.getFileType() == null || photo.getFileType() != 2) {
            throw new ServiceException("只能为视频关联 IMU");
        }
        return photo;
    }

    private BizPhoto findVideoByStem(List<BizPhoto> videos, String stem) {
        if (StringUtils.isEmpty(stem)) {
            return null;
        }
        for (BizPhoto v : videos) {
            String vs = videoStem(v.getFileName());
            if (stemsMatch(vs, stem)) {
                return v;
            }
        }
        // 二次：用日期时间片段匹配 VID_20261222_161027 ↔ 20261222_161027
        Matcher m = DATE_TIME.matcher(stem);
        if (m.find()) {
            String dt = m.group(1);
            for (BizPhoto v : videos) {
                String name = v.getFileName() == null ? "" : v.getFileName();
                if (name.contains(dt)) {
                    return v;
                }
            }
        }
        return null;
    }

    private static boolean stemsMatch(String a, String b) {
        if (StringUtils.isEmpty(a) || StringUtils.isEmpty(b)) {
            return false;
        }
        if (a.equalsIgnoreCase(b)) {
            return true;
        }
        String al = a.toLowerCase(Locale.ROOT);
        String bl = b.toLowerCase(Locale.ROOT);
        return al.contains(bl) || bl.contains(al);
    }

    private static File videoParent(BizPhoto video) {
        if (video == null || StringUtils.isEmpty(video.getFilePath())) {
            return null;
        }
        File f = new File(video.getFilePath());
        File parent = f.getParentFile();
        return parent;
    }

    private static List<String> fileNames(List<File> files) {
        List<String> names = new ArrayList<String>();
        for (File f : files) {
            names.add(f.getName());
        }
        Collections.sort(names);
        return names;
    }

    private static String baseName(String name) {
        String n = new File(name).getName();
        int dot = n.lastIndexOf('.');
        return dot > 0 ? n.substring(0, dot) : n;
    }

    private static String videoStem(String fileName) {
        return baseName(fileName == null ? "" : fileName);
    }

    private static String imuStem(String baseWithoutExt) {
        if (StringUtils.isEmpty(baseWithoutExt)) {
            return "";
        }
        String s = baseWithoutExt;
        // 可能连续后缀，多剥几次
        for (int i = 0; i < 3; i++) {
            String next = STEM_STRIP.matcher(s).replaceAll("");
            if (next.equals(s)) {
                break;
            }
            s = next;
        }
        return s;
    }

    private static String buildMessage(int matchedVideos, int unmatchedStems, int copied) {
        StringBuilder sb = new StringBuilder();
        sb.append("已匹配 ").append(matchedVideos).append(" 个视频，复制 ").append(copied).append(" 个文件");
        if (unmatchedStems > 0) {
            sb.append("；").append(unmatchedStems).append(" 组 csv 未找到同名视频（请保持视频名含 VID_时间戳）");
        }
        return sb.toString();
    }
}
