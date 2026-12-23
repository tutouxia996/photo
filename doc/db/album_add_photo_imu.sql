-- 视频 IMU 侧车关联（OpenCamera Sensors 等：gyro/accel/timestamps）
-- 库：photo

ALTER TABLE biz_photo
  ADD COLUMN imu_dir varchar(500) DEFAULT NULL COMMENT 'IMU侧车目录（通常与视频同目录）' AFTER remark,
  ADD COLUMN imu_ready tinyint DEFAULT 0 COMMENT '是否已关联可用IMU：0否 1是' AFTER imu_dir,
  ADD COLUMN imu_files varchar(1000) DEFAULT NULL COMMENT '已关联IMU文件名，逗号分隔' AFTER imu_ready;
