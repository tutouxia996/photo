package com.sq.admin.bookshelf.controller;

import com.sq.admin.bookshelf.support.BookshelfAccessHelper;
import com.sq.bus.domain.BizSimBook;
import com.sq.bus.service.IBizSimBookService;
import com.sq.common.core.controller.BaseController;
import com.sq.common.core.domain.AjaxResult;
import com.sq.common.utils.StringUtils;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.core.io.FileSystemResource;
import org.springframework.core.io.Resource;
import org.springframework.http.HttpHeaders;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.DeleteMapping;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.PutMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.multipart.MultipartFile;

import java.io.File;
import java.net.URLEncoder;
import java.util.ArrayList;
import java.util.Collection;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * 仿真书架图书（按账号隔离，超管可看全部）
 */
@RestController
@RequestMapping("/bookshelf/book")
public class BizSimBookController extends BaseController {

    @Autowired
    private IBizSimBookService bookService;

    @Autowired
    private BookshelfAccessHelper accessHelper;

    private String requireUser() {
        String username = accessHelper.currentUsername();
        if (StringUtils.isEmpty(username)) {
            throw new com.sq.common.exception.ServiceException("未登录");
        }
        return username;
    }

    @GetMapping("/list")
    public AjaxResult list() {
        String username = requireUser();
        return success(bookService.listForUser(username, accessHelper.isSuperAdmin()));
    }

    @PostMapping("/upload")
    public AjaxResult upload(@RequestParam("file") MultipartFile file,
                             @RequestParam(value = "cover", required = false) MultipartFile cover,
                             @RequestParam(value = "spine", required = false) MultipartFile spine,
                             @RequestParam(value = "title", required = false) String title,
                             @RequestParam(value = "shortTitle", required = false) String shortTitle,
                             @RequestParam(value = "extension", required = false) String extension,
                             @RequestParam(value = "spineColors", required = false) String spineColors,
                             @RequestParam(value = "spineWidth", required = false) String spineWidth,
                             @RequestParam(value = "spineHeight", required = false) String spineHeight,
                             @RequestParam(value = "textLight", required = false) String textLight,
                             @RequestParam(value = "spineVersion", required = false) String spineVersion,
                             @RequestParam(value = "stance", required = false) String stance,
                             @RequestParam(value = "shelfRow", required = false) String shelfRow,
                             @RequestParam(value = "shelfX", required = false) String shelfX) throws Exception {
        String username = requireUser();
        Map<String, String> meta = new HashMap<String, String>();
        if (title != null) meta.put("title", title);
        if (shortTitle != null) meta.put("shortTitle", shortTitle);
        if (extension != null) meta.put("extension", extension);
        if (spineColors != null) meta.put("spineColors", spineColors);
        if (spineWidth != null) meta.put("spineWidth", spineWidth);
        if (spineHeight != null) meta.put("spineHeight", spineHeight);
        if (textLight != null) meta.put("textLight", textLight);
        if (spineVersion != null) meta.put("spineVersion", spineVersion);
        if (stance != null) meta.put("stance", stance);
        if (shelfRow != null) meta.put("shelfRow", shelfRow);
        if (shelfX != null) meta.put("shelfX", shelfX);
        return success(bookService.uploadBook(file, cover, spine, meta, username));
    }

    @PutMapping("/{bookId:\\d+}")
    public AjaxResult update(@PathVariable Long bookId, @RequestBody Map<String, Object> body) {
        String username = requireUser();
        boolean superAdmin = accessHelper.isSuperAdmin();
        if (body != null && body.get("stance") != null) {
            bookService.updateStance(bookId, String.valueOf(body.get("stance")), username, superAdmin);
        }
        BizSimBook book = bookService.requireAccessible(bookId, username, superAdmin);
        return success(book);
    }

    /** 保存阅读进度（页码 / EPUB CFI） */
    @PutMapping("/{bookId:\\d+}/progress")
    public AjaxResult progress(@PathVariable Long bookId, @RequestBody Map<String, Object> body) {
        String username = requireUser();
        boolean superAdmin = accessHelper.isSuperAdmin();
        String engine = body == null || body.get("engine") == null ? null : String.valueOf(body.get("engine"));
        Integer page = null;
        if (body != null && body.get("page") != null && StringUtils.isNotEmpty(String.valueOf(body.get("page")))) {
            try {
                page = Integer.valueOf(String.valueOf(body.get("page")));
            } catch (Exception ignored) {
                page = null;
            }
        }
        String cfi = null;
        if (body != null && body.get("foliateCfi") != null) {
            cfi = String.valueOf(body.get("foliateCfi"));
        } else if (body != null && body.get("cfi") != null) {
            cfi = String.valueOf(body.get("cfi"));
        }
        bookService.updateProgress(bookId, engine, page, cfi, username, superAdmin);
        return success(bookService.requireAccessible(bookId, username, superAdmin));
    }

    @PutMapping("/sort")
    public AjaxResult sort(@RequestBody Map<String, Object> body) {
        String username = requireUser();
        List<Map<String, Object>> items = new ArrayList<>();
        Object raw = body == null ? null : body.get("items");
        if (raw instanceof Collection) {
            for (Object o : (Collection<?>) raw) {
                if (o instanceof Map) {
                    @SuppressWarnings("unchecked")
                    Map<String, Object> m = (Map<String, Object>) o;
                    items.add(m);
                }
            }
        }
        bookService.updateSort(items, username, accessHelper.isSuperAdmin());
        return success();
    }

    @DeleteMapping("/{bookId:\\d+}")
    public AjaxResult remove(@PathVariable Long bookId) {
        String username = requireUser();
        List<Long> ids = new ArrayList<>();
        ids.add(bookId);
        return toAjax(bookService.removeBooks(ids, username, accessHelper.isSuperAdmin()) ? 1 : 0);
    }

    @DeleteMapping("/batch")
    public AjaxResult removeBatch(@RequestBody Map<String, Object> body) {
        String username = requireUser();
        List<Long> ids = new ArrayList<>();
        Object raw = body == null ? null : body.get("bookIds");
        if (raw instanceof Collection) {
            for (Object v : (Collection<?>) raw) {
                if (v != null) {
                    ids.add(Long.valueOf(String.valueOf(v)));
                }
            }
        }
        return toAjax(bookService.removeBooks(ids, username, accessHelper.isSuperAdmin()) ? 1 : 0);
    }

    /**
     * 鉴权下载原文（封面/书脊走静态 /album/files/bookshelf/**）
     */
    @GetMapping("/{bookId:\\d+}/content")
    public ResponseEntity<Resource> content(@PathVariable Long bookId) {
        String username = requireUser();
        BizSimBook book = bookService.requireAccessible(bookId, username, accessHelper.isSuperAdmin());
        if (StringUtils.isEmpty(book.getFilePath())) {
            throw new com.sq.common.exception.ServiceException("原文不存在");
        }
        File file = new File(book.getFilePath());
        if (!file.isFile()) {
            throw new com.sq.common.exception.ServiceException("原文文件丢失");
        }
        String downloadName = StringUtils.isNotEmpty(book.getFileName())
                ? book.getFileName()
                : ("book." + (book.getExtension() == null ? "bin" : book.getExtension()));
        String encoded;
        try {
            encoded = URLEncoder.encode(downloadName, "UTF-8").replace("+", "%20");
        } catch (java.io.UnsupportedEncodingException e) {
            encoded = "book";
        }
        MediaType mediaType = guessMediaType(book.getExtension(), downloadName);
        return ResponseEntity.ok()
                .header(HttpHeaders.CONTENT_DISPOSITION, "inline; filename*=UTF-8''" + encoded)
                .contentLength(file.length())
                .contentType(mediaType)
                .body(new FileSystemResource(file));
    }

    private static MediaType guessMediaType(String extension, String fileName) {
        String ext = extension == null ? "" : extension.toLowerCase(Locale.ROOT);
        if (StringUtils.isEmpty(ext) && fileName != null && fileName.contains(".")) {
            ext = fileName.substring(fileName.lastIndexOf('.') + 1).toLowerCase(Locale.ROOT);
        }
        switch (ext) {
            case "pdf":
                return MediaType.APPLICATION_PDF;
            case "epub":
                return MediaType.parseMediaType("application/epub+zip");
            case "txt":
                return MediaType.TEXT_PLAIN;
            case "rtf":
                return MediaType.parseMediaType("application/rtf");
            case "jpg":
            case "jpeg":
                return MediaType.IMAGE_JPEG;
            case "png":
                return MediaType.IMAGE_PNG;
            case "webp":
                return MediaType.parseMediaType("image/webp");
            case "gif":
                return MediaType.IMAGE_GIF;
            default:
                return MediaType.APPLICATION_OCTET_STREAM;
        }
    }
}
