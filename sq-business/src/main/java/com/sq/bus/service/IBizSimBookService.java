package com.sq.bus.service;

import com.baomidou.mybatisplus.extension.service.IService;
import com.sq.bus.domain.BizSimBook;
import org.springframework.web.multipart.MultipartFile;

import java.util.List;
import java.util.Map;

public interface IBizSimBookService extends IService<BizSimBook> {

    List<BizSimBook> listForUser(String username, boolean superAdmin);

    BizSimBook findDuplicate(String username, String title, String extension);

    BizSimBook uploadBook(MultipartFile file, MultipartFile cover, MultipartFile spine,
                          Map<String, String> meta, String username) throws Exception;

    boolean updateStance(Long bookId, String stance, String username, boolean superAdmin);

    boolean updateProgress(Long bookId, String engine, Integer page, String cfi,
                           String username, boolean superAdmin);

    boolean updateSort(List<Map<String, Object>> items, String username, boolean superAdmin);

    boolean removeBooks(List<Long> bookIds, String username, boolean superAdmin);

    BizSimBook requireAccessible(Long bookId, String username, boolean superAdmin);
}
