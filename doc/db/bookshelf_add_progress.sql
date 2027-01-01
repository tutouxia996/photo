-- 仿真书架：补充阅读进度字段（已执行 bookshelf_init.sql 的库再跑本脚本）
USE `photo`;

ALTER TABLE `biz_sim_book`
  ADD COLUMN `progress_engine` varchar(32) DEFAULT NULL COMMENT '阅读引擎：pdf/txt/foliate/image' AFTER `sort_index`,
  ADD COLUMN `progress_page` int(11) DEFAULT NULL COMMENT '阅读页码/位置序号' AFTER `progress_engine`,
  ADD COLUMN `progress_cfi` varchar(2000) DEFAULT NULL COMMENT 'EPUB 等 CFI 定位' AFTER `progress_page`,
  ADD COLUMN `progress_updated_at` datetime DEFAULT NULL COMMENT '阅读进度更新时间' AFTER `progress_cfi`;
