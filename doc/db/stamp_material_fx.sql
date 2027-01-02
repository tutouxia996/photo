-- 邮票材质效果开关（默认全关）
-- 已有库执行本脚本；全新安装也可并入 stamp_init.sql
USE `photo`;

ALTER TABLE `biz_stamp`
  ADD COLUMN `fx_gloss`  char(1) DEFAULT '0' COMMENT '反光清漆/箔面（0关 1开）' AFTER `remark`,
  ADD COLUMN `fx_emboss` char(1) DEFAULT '0' COMMENT '轻微凹凸浮雕（0关 1开）' AFTER `fx_gloss`,
  ADD COLUMN `fx_pin`    char(1) DEFAULT '0' COMMENT '针打微孔高光（0关 1开）' AFTER `fx_emboss`,
  ADD COLUMN `fx_pin_cfg` varchar(500) DEFAULT NULL COMMENT '针打微孔参数JSON text/angle/density/phase' AFTER `fx_pin`;
