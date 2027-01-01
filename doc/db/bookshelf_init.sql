-- 仿真书架：服务端存储（按账号隔离，超管可看全部）
-- 执行：管道导入到 photo 库
-- 还原：doc/db/bookshelf_rollback.sql

USE `photo`;

CREATE TABLE IF NOT EXISTS `biz_sim_book` (
  `book_id`        bigint(20)    NOT NULL AUTO_INCREMENT COMMENT '图书ID',
  `title`          varchar(256)  NOT NULL DEFAULT '' COMMENT '标题',
  `short_title`    varchar(128)  DEFAULT '' COMMENT '短标题',
  `extension`      varchar(32)   NOT NULL DEFAULT '' COMMENT '扩展名',
  `file_name`      varchar(256)  DEFAULT '' COMMENT '原始文件名',
  `file_size`      bigint(20)    DEFAULT 0 COMMENT '文件字节数',
  `file_path`      varchar(512)  DEFAULT '' COMMENT '原文磁盘绝对路径',
  `file_url`       varchar(512)  DEFAULT '' COMMENT '原文相对URL（仅内部/备份，阅读走鉴权接口）',
  `cover_url`      varchar(512)  DEFAULT '' COMMENT '封面静态URL',
  `spine_url`      varchar(512)  DEFAULT '' COMMENT '书脊静态URL',
  `spine_colors`   varchar(512)  DEFAULT NULL COMMENT '书脊色板JSON',
  `spine_width`    int(11)       DEFAULT 18 COMMENT '书脊宽度',
  `spine_height`   int(11)       DEFAULT 160 COMMENT '书脊高度',
  `text_light`     tinyint(1)    DEFAULT 0 COMMENT '书脊文字是否浅色',
  `spine_version`  int(11)       DEFAULT 9 COMMENT '书脊生成版本',
  `stance`         varchar(32)   DEFAULT 'upright' COMMENT '摆放：upright/flat/leanLeft/leanRight/showcase',
  `shelf_row`      int(11)       NOT NULL DEFAULT 0 COMMENT '搁板层：0起',
  `shelf_x`        int(11)       NOT NULL DEFAULT 0 COMMENT '同层水平位置px',
  `sort_index`     int(11)       DEFAULT 0 COMMENT '同层内排序',
  `progress_engine` varchar(32)  DEFAULT NULL COMMENT '阅读引擎：pdf/txt/foliate/image',
  `progress_page`   int(11)      DEFAULT NULL COMMENT '阅读页码/位置序号',
  `progress_cfi`    varchar(2000) DEFAULT NULL COMMENT 'EPUB 等 CFI 定位',
  `progress_updated_at` datetime DEFAULT NULL COMMENT '阅读进度更新时间',
  `create_by`      varchar(64)   DEFAULT '' COMMENT '所有者',
  `create_time`    datetime      DEFAULT NULL COMMENT '创建时间',
  `update_by`      varchar(64)   DEFAULT '' COMMENT '更新者',
  `update_time`    datetime      DEFAULT NULL COMMENT '更新时间',
  `remark`         varchar(500)  DEFAULT NULL COMMENT '备注',
  PRIMARY KEY (`book_id`),
  KEY `idx_create_by` (`create_by`),
  KEY `idx_owner_title_ext` (`create_by`, `title`, `extension`),
  KEY `idx_sort` (`create_by`, `sort_index`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='仿真书架图书';

-- 权限按钮（书架页在前端 constantRoutes，此处仅挂 API 权限）
INSERT IGNORE INTO `sys_menu` VALUES
(3200,'仿真书架权限',0,99,'bookshelf',NULL,'',1,0,'M','1','0','','documentation','admin',NOW(),'',NULL,'仿真书架 API 权限目录（隐藏）','0'),
(3201,'书架查询',3200,1,'','','',1,0,'F','0','0','bookshelf:book:list','#','admin',NOW(),'',NULL,'','0'),
(3202,'书架上传',3200,2,'','','',1,0,'F','0','0','bookshelf:book:upload','#','admin',NOW(),'',NULL,'','0'),
(3203,'书架编辑',3200,3,'','','',1,0,'F','0','0','bookshelf:book:edit','#','admin',NOW(),'',NULL,'','0'),
(3204,'书架删除',3200,4,'','','',1,0,'F','0','0','bookshelf:book:remove','#','admin',NOW(),'',NULL,'','0');

INSERT IGNORE INTO `sys_role_menu` VALUES
(1,3200),(1,3201),(1,3202),(1,3203),(1,3204);
