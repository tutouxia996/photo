-- 仿真书架：同层水平自由位置（像素，相对搁板左侧）
USE `photo`;

ALTER TABLE `biz_sim_book`
  ADD COLUMN `shelf_x` int(11) NOT NULL DEFAULT 0 COMMENT '同层水平位置px' AFTER `shelf_row`;
