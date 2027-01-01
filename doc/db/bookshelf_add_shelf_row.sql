-- 仿真书架：图书所在搁板层（已执行 bookshelf_init 的库再跑）
USE `photo`;

ALTER TABLE `biz_sim_book`
  ADD COLUMN `shelf_row` int(11) NOT NULL DEFAULT 0 COMMENT '搁板层：0起' AFTER `stance`;
