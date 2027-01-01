-- 仿真书架模块数据库还原
-- 执行：管道导入到 photo 库

USE `photo`;

DELETE FROM `sys_role_menu` WHERE `menu_id` BETWEEN 3200 AND 3299;

DELETE FROM `sys_menu` WHERE `id` BETWEEN 3200 AND 3299;
DELETE FROM `sys_menu` WHERE `perms` LIKE 'bookshelf:%';

DROP TABLE IF EXISTS `biz_sim_book`;
