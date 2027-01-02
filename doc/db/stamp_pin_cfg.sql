-- 若已执行过旧版 stamp_material_fx.sql（无 fx_pin_cfg），补跑本脚本
USE `photo`;

ALTER TABLE `biz_stamp`
  ADD COLUMN `fx_pin_cfg` varchar(500) DEFAULT NULL COMMENT '针打微孔参数JSON text/angle/density/phase' AFTER `fx_pin`;
