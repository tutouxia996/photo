package com.sq.bus.service.impl;

import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.baomidou.mybatisplus.extension.service.impl.ServiceImpl;
import com.sq.bus.config.AlbumProperties;
import com.sq.bus.domain.BizSimBook;
import com.sq.bus.mapper.BizSimBookMapper;
import com.sq.bus.service.IBizSimBookService;
import com.sq.common.exception.ServiceException;
import com.sq.common.utils.StringUtils;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.multipart.MultipartFile;

import java.io.File;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Date;
import java.util.List;
import java.util.Locale;
import java.util.Map;

@Service
public class BizSimBookServiceImpl extends ServiceImpl<BizSimBookMapper, BizSimBook>
        implements IBizSimBookService {

    private static final String URL_PREFIX = "/album/files/bookshelf/";

    @Autowired
    private AlbumProperties albumProperties;

    @Override
    public List<BizSimBook> listForUser(String username, boolean superAdmin) {
        LambdaQueryWrapper<BizSimBook> q = new LambdaQueryWrapper<>();
        if (!superAdmin) {
            q.eq(BizSimBook::getCreateBy, username);
        }
        q.orderByAsc(BizSimBook::getShelfRow)
                .orderByAsc(BizSimBook::getShelfX)
                .orderByAsc(BizSimBook::getSortIndex)
                .orderByAsc(BizSimBook::getBookId);
        return list(q);
    }

    @Override
    public BizSimBook findDuplicate(String username, String title, String extension) {
        if (StringUtils.isEmpty(username) || StringUtils.isEmpty(title)) {
            return null;
        }
        return getOne(new LambdaQueryWrapper<BizSimBook>()
                .eq(BizSimBook::getCreateBy, username)
                .eq(BizSimBook::getTitle, title)
                .eq(BizSimBook::getExtension, normalizeExt(extension))
                .last("LIMIT 1"));
    }

    @Override
    @Transactional(rollbackFor = Exception.class)
    public BizSimBook uploadBook(MultipartFile file, MultipartFile cover, MultipartFile spine,
                                 Map<String, String> meta, String username) throws Exception {
        if (file == null || file.isEmpty()) {
            throw new ServiceException("上传文件不能为空");
        }
        if (StringUtils.isEmpty(username)) {
            throw new ServiceException("未登录");
        }
        String title = trimTo(meta == null ? null : meta.get("title"), 256);
        if (StringUtils.isEmpty(title)) {
            title = trimTo(file.getOriginalFilename(), 256);
        }
        String extension = normalizeExt(meta == null ? null : meta.get("extension"));
        if (StringUtils.isEmpty(extension)) {
            extension = guessExt(file.getOriginalFilename());
        }
        if (findDuplicate(username, title, extension) != null) {
            throw new ServiceException("已在书架：" + title + "." + extension);
        }

        Date now = new Date();
        BizSimBook book = new BizSimBook();
        book.setTitle(title);
        book.setShortTitle(trimTo(meta == null ? null : meta.get("shortTitle"), 128));
        if (StringUtils.isEmpty(book.getShortTitle())) {
            book.setShortTitle(title.length() > 12 ? title.substring(0, 12) : title);
        }
        book.setExtension(extension);
        book.setFileName(trimTo(file.getOriginalFilename(), 256));
        book.setFileSize(file.getSize());
        book.setSpineColors(trimTo(meta == null ? null : meta.get("spineColors"), 512));
        book.setSpineWidth(parseInt(meta == null ? null : meta.get("spineWidth"), 18));
        book.setSpineHeight(parseInt(meta == null ? null : meta.get("spineHeight"), 160));
        book.setTextLight(parseBool(meta == null ? null : meta.get("textLight"), false));
        book.setSpineVersion(parseInt(meta == null ? null : meta.get("spineVersion"), 9));
        book.setStance(normalizeStance(meta == null ? null : meta.get("stance")));
        book.setShelfRow(Math.max(0, parseInt(meta == null ? null : meta.get("shelfRow"), 0)));
        book.setShelfX(Math.max(0, parseInt(meta == null ? null : meta.get("shelfX"), 0)));
        book.setSortIndex(0);
        book.setCreateBy(username);
        book.setCreateTime(now);
        book.setUpdateBy(username);
        book.setUpdateTime(now);
        // 先占位拿到 bookId
        book.setFilePath("");
        book.setFileUrl("");
        book.setCoverUrl("");
        book.setSpineUrl("");
        save(book);

        // 同一搁板层其余书 sort_index +1，新书置顶该层
        List<BizSimBook> rest = list(new LambdaQueryWrapper<BizSimBook>()
                .eq(BizSimBook::getCreateBy, username)
                .eq(BizSimBook::getShelfRow, book.getShelfRow())
                .ne(BizSimBook::getBookId, book.getBookId())
                .orderByAsc(BizSimBook::getSortIndex));
        for (int i = 0; i < rest.size(); i++) {
            BizSimBook b = rest.get(i);
            b.setSortIndex(i + 1);
            b.setUpdateBy(username);
            b.setUpdateTime(now);
            updateById(b);
        }

        File dir = bookDir(username, book.getBookId());
        if (!dir.exists() && !dir.mkdirs()) {
            removeById(book.getBookId());
            throw new ServiceException("无法创建存储目录");
        }

        try {
            String bookFileName = "book." + extension;
            File bookFile = new File(dir, bookFileName);
            file.transferTo(bookFile);

            File coverFile = new File(dir, "cover.png");
            if (cover != null && !cover.isEmpty()) {
                cover.transferTo(coverFile);
            } else if (!coverFile.exists()) {
                // 无封面时仍占位空文件，避免前端 404 刷屏
                Files.write(coverFile.toPath(), new byte[0]);
            }

            File spineFile = new File(dir, "spine.png");
            if (spine != null && !spine.isEmpty()) {
                spine.transferTo(spineFile);
            } else if (!spineFile.exists()) {
                Files.write(spineFile.toPath(), new byte[0]);
            }

            String relBase = safeUserDir(username) + "/" + book.getBookId();
            book.setFilePath(bookFile.getAbsolutePath());
            book.setFileUrl(URL_PREFIX + relBase + "/" + bookFileName);
            book.setCoverUrl(URL_PREFIX + relBase + "/cover.png");
            book.setSpineUrl(URL_PREFIX + relBase + "/spine.png");
            book.setFileSize(bookFile.length());
            book.setUpdateTime(new Date());
            updateById(book);
            return book;
        } catch (Exception e) {
            deleteDirectoryQuietly(dir);
            removeById(book.getBookId());
            throw e;
        }
    }

    @Override
    public boolean updateStance(Long bookId, String stance, String username, boolean superAdmin) {
        BizSimBook book = requireAccessible(bookId, username, superAdmin);
        book.setStance(normalizeStance(stance));
        book.setUpdateBy(username);
        book.setUpdateTime(new Date());
        return updateById(book);
    }

    @Override
    public boolean updateProgress(Long bookId, String engine, Integer page, String cfi,
                                  String username, boolean superAdmin) {
        BizSimBook book = requireAccessible(bookId, username, superAdmin);
        Date now = new Date();
        book.setProgressEngine(trimTo(engine, 32));
        book.setProgressPage(page == null || page < 1 ? 1 : page);
        String cfiVal = cfi == null ? null : cfi.trim();
        if (cfiVal != null && cfiVal.length() > 2000) {
            cfiVal = cfiVal.substring(0, 2000);
        }
        book.setProgressCfi(StringUtils.isEmpty(cfiVal) ? null : cfiVal);
        book.setProgressUpdatedAt(now);
        book.setUpdateBy(username);
        book.setUpdateTime(now);
        return updateById(book);
    }

    @Override
    @Transactional(rollbackFor = Exception.class)
    public boolean updateSort(List<Map<String, Object>> items, String username, boolean superAdmin) {
        if (items == null || items.isEmpty()) {
            return true;
        }
        Date now = new Date();
        for (Map<String, Object> item : items) {
            if (item == null || item.get("bookId") == null) {
                continue;
            }
            Long bookId = Long.valueOf(String.valueOf(item.get("bookId")));
            BizSimBook book = requireAccessible(bookId, username, superAdmin);
            int sortIndex = 0;
            if (item.get("sortIndex") != null) {
                sortIndex = Integer.parseInt(String.valueOf(item.get("sortIndex")));
            }
            book.setSortIndex(sortIndex);
            if (item.get("shelfRow") != null && StringUtils.isNotEmpty(String.valueOf(item.get("shelfRow")))) {
                try {
                    book.setShelfRow(Math.max(0, Integer.parseInt(String.valueOf(item.get("shelfRow")))));
                } catch (Exception ignored) {
                    // keep existing
                }
            }
            if (item.get("shelfX") != null && StringUtils.isNotEmpty(String.valueOf(item.get("shelfX")))) {
                try {
                    book.setShelfX(Math.max(0, Integer.parseInt(String.valueOf(item.get("shelfX")))));
                } catch (Exception ignored) {
                    // keep existing
                }
            }
            book.setUpdateBy(username);
            book.setUpdateTime(now);
            updateById(book);
        }
        return true;
    }

    @Override
    @Transactional(rollbackFor = Exception.class)
    public boolean removeBooks(List<Long> bookIds, String username, boolean superAdmin) {
        if (bookIds == null || bookIds.isEmpty()) {
            return true;
        }
        List<BizSimBook> toDelete = new ArrayList<>();
        for (Long id : bookIds) {
            toDelete.add(requireAccessible(id, username, superAdmin));
        }
        for (BizSimBook book : toDelete) {
            File dir = bookDir(book.getCreateBy(), book.getBookId());
            deleteDirectoryQuietly(dir);
            removeById(book.getBookId());
        }
        // 重排剩余
        List<BizSimBook> left = listForUser(username, false);
        // 超管批量删他人书时，只重排当前用户自己的；他人书架留给各自下次加载
        if (!superAdmin || toDelete.stream().allMatch(b -> username.equals(b.getCreateBy()))) {
            Date now = new Date();
            for (int i = 0; i < left.size(); i++) {
                BizSimBook b = left.get(i);
                if (b.getSortIndex() != null && b.getSortIndex() == i) {
                    continue;
                }
                b.setSortIndex(i);
                b.setUpdateBy(username);
                b.setUpdateTime(now);
                updateById(b);
            }
        }
        return true;
    }

    @Override
    public BizSimBook requireAccessible(Long bookId, String username, boolean superAdmin) {
        BizSimBook book = getById(bookId);
        if (book == null) {
            throw new ServiceException("图书不存在");
        }
        if (!superAdmin && (StringUtils.isEmpty(username) || !username.equals(book.getCreateBy()))) {
            throw new ServiceException("无权操作该图书");
        }
        return book;
    }

    private File bookDir(String username, Long bookId) {
        File root = new File(albumProperties.getLocalRoot(), "bookshelf");
        return new File(new File(root, safeUserDir(username)), String.valueOf(bookId));
    }

    private static String safeUserDir(String username) {
        String raw = StringUtils.isEmpty(username) ? "anonymous" : username.trim();
        String cleaned = raw.replaceAll("[^a-zA-Z0-9._\\-@]", "_");
        if (cleaned.isEmpty() || ".".equals(cleaned) || "..".equals(cleaned)) {
            return "user";
        }
        return cleaned;
    }

    private static String normalizeExt(String ext) {
        if (StringUtils.isEmpty(ext)) {
            return "";
        }
        String e = ext.trim().toLowerCase(Locale.ROOT);
        if (e.startsWith(".")) {
            e = e.substring(1);
        }
        return e;
    }

    private static String guessExt(String fileName) {
        if (StringUtils.isEmpty(fileName) || !fileName.contains(".")) {
            return "bin";
        }
        return normalizeExt(fileName.substring(fileName.lastIndexOf('.') + 1));
    }

    private static String normalizeStance(String stance) {
        if (StringUtils.isEmpty(stance)) {
            return "upright";
        }
        switch (stance) {
            case "flat":
            case "leanLeft":
            case "leanRight":
            case "showcase":
            case "upright":
                return stance;
            default:
                return "upright";
        }
    }

    private static String trimTo(String value, int max) {
        if (value == null) {
            return "";
        }
        String v = value.trim();
        if (v.length() > max) {
            return v.substring(0, max);
        }
        return v;
    }

    private static int parseInt(String raw, int def) {
        if (StringUtils.isEmpty(raw)) {
            return def;
        }
        try {
            return Integer.parseInt(raw.trim());
        } catch (Exception e) {
            return def;
        }
    }

    private static boolean parseBool(String raw, boolean def) {
        if (StringUtils.isEmpty(raw)) {
            return def;
        }
        String v = raw.trim().toLowerCase(Locale.ROOT);
        if ("1".equals(v) || "true".equals(v) || "yes".equals(v)) {
            return true;
        }
        if ("0".equals(v) || "false".equals(v) || "no".equals(v)) {
            return false;
        }
        return def;
    }

    private static void deleteDirectoryQuietly(File dir) {
        if (dir == null || !dir.exists()) {
            return;
        }
        File[] children = dir.listFiles();
        if (children != null) {
            for (File child : children) {
                if (child.isDirectory()) {
                    deleteDirectoryQuietly(child);
                } else {
                    //noinspection ResultOfMethodCallIgnored
                    child.delete();
                }
            }
        }
        //noinspection ResultOfMethodCallIgnored
        dir.delete();
    }
}
