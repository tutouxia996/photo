-- 本地 3D 高斯重建任务表：已有 photo 库增量执行
-- 全新安装也可单独执行本脚本

USE `photo`;

CREATE TABLE IF NOT EXISTS `biz_splat_job` (
  `job_id`      bigint(20)      NOT NULL AUTO_INCREMENT COMMENT '任务ID',
  `photo_id`    bigint(20)      NOT NULL COMMENT '源视频 photo_id',
  `album_id`    bigint(20)      DEFAULT NULL COMMENT '相册ID',
  `status`      varchar(32)     NOT NULL DEFAULT 'pending' COMMENT 'pending/running/ready/failed/cancelled',
  `step`        varchar(64)     DEFAULT NULL COMMENT '当前步骤',
  `message`     varchar(500)    DEFAULT NULL COMMENT '进度或错误信息',
  `job_dir`     varchar(500)    DEFAULT NULL COMMENT '本机任务目录',
  `ply_rel`     varchar(255)    DEFAULT NULL COMMENT '相对 job_dir 的 ply 路径',
  `cover_rel`   varchar(255)    DEFAULT NULL COMMENT '相对 job_dir 的封面',
  `frame_count` int(11)         DEFAULT NULL COMMENT '抽帧数',
  `pid`         bigint(20)      DEFAULT NULL COMMENT '本机进程 PID（可选）',
  `create_by`   varchar(64)     DEFAULT NULL,
  `create_time` datetime        DEFAULT NULL,
  `update_time` datetime        DEFAULT NULL,
  `start_time`  datetime        DEFAULT NULL,
  `finish_time` datetime        DEFAULT NULL,
  PRIMARY KEY (`job_id`),
  KEY `idx_splat_photo` (`photo_id`),
  KEY `idx_splat_status` (`status`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='本地3D高斯重建任务';
