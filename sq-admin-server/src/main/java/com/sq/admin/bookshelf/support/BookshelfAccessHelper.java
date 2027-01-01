package com.sq.admin.bookshelf.support;

import com.sq.bus.domain.BizSimBook;
import com.sq.common.core.domain.AjaxResult;
import com.sq.common.core.domain.entity.SysRole;
import com.sq.common.core.domain.model.LoginUser;
import com.sq.common.utils.SecurityUtils;
import com.sq.common.utils.StringUtils;
import org.springframework.stereotype.Component;
import org.springframework.util.CollectionUtils;

/**
 * 仿真书架资源级权限：本人可读写；超管可查改全部。
 */
@Component
public class BookshelfAccessHelper {

    private static final String ALL_PERMISSION = "*:*:*";
    private static final String SUPER_ADMIN_ROLE = "admin";

    public boolean isSuperAdmin() {
        LoginUser loginUser = (LoginUser) SecurityUtils.getLoginUser();
        if (loginUser == null || loginUser.getUser() == null) {
            return false;
        }
        if (loginUser.getUser().isAdmin()) {
            return true;
        }
        if (!CollectionUtils.isEmpty(loginUser.getPermissions())
                && loginUser.getPermissions().contains(ALL_PERMISSION)) {
            return true;
        }
        if (!CollectionUtils.isEmpty(loginUser.getUser().getRoles())) {
            for (SysRole role : loginUser.getUser().getRoles()) {
                if (role != null && SUPER_ADMIN_ROLE.equals(role.getRoleKey())) {
                    return true;
                }
            }
        }
        return false;
    }

    public String currentUsername() {
        try {
            return SecurityUtils.getUsername();
        } catch (Exception e) {
            return null;
        }
    }

    public boolean canAccess(BizSimBook book) {
        if (book == null) {
            return false;
        }
        if (isSuperAdmin()) {
            return true;
        }
        String username = currentUsername();
        return StringUtils.isNotEmpty(username) && username.equals(book.getCreateBy());
    }

    public AjaxResult denyIfCannotAccess(BizSimBook book) {
        if (book == null) {
            return AjaxResult.error("图书不存在");
        }
        if (!canAccess(book)) {
            return AjaxResult.error("无权操作该图书");
        }
        return null;
    }
}
