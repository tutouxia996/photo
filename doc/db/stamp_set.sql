-- 邮票套票分组（已有库增量迁移）
-- 全新安装可只跑 stamp_init.sql（已含本表与 biz_stamp.set_id 字段）。
-- 若 biz_stamp 已有 set_id / sort_in_set，跳过下方 ALTER 即可。
USE `photo`;

CREATE TABLE IF NOT EXISTS `biz_stamp_set` (
  `set_id`        bigint(20)    NOT NULL AUTO_INCREMENT COMMENT '套票ID',
  `title`         varchar(200)  NOT NULL COMMENT '套名',
  `catalog_no`    varchar(64)   DEFAULT NULL COMMENT '套志号（可选）',
  `issue_year`    int(11)       DEFAULT NULL COMMENT '发行年（可选）',
  `remark`        varchar(500)  DEFAULT NULL COMMENT '备注',
  `create_by`     varchar(64)   DEFAULT '' COMMENT '所有者',
  `create_time`   datetime      DEFAULT NULL COMMENT '创建时间',
  `update_by`     varchar(64)   DEFAULT '' COMMENT '更新者',
  `update_time`   datetime      DEFAULT NULL COMMENT '更新时间',
  `del_flag`      char(1)       DEFAULT '0' COMMENT '删除标志（0存在 2删除）',
  PRIMARY KEY (`set_id`),
  KEY `idx_create_by` (`create_by`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='私有邮票套票';

-- 已有库增量：biz_stamp 挂套外键（列已存在时报错可忽略）
ALTER TABLE `biz_stamp`
  ADD COLUMN `set_id` bigint(20) DEFAULT NULL COMMENT '所属套票ID' AFTER `remark`,
  ADD COLUMN `sort_in_set` int(11) DEFAULT NULL COMMENT '套内顺序' AFTER `set_id`,
  ADD KEY `idx_set_id` (`set_id`);
