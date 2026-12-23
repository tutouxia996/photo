package com.sq.bus.config;

import lombok.Data;
import org.springframework.boot.context.properties.ConfigurationProperties;
import org.springframework.stereotype.Component;

import java.util.ArrayList;
import java.util.List;

/**
 * 相册业务配置
 */
@Data
@Component
@ConfigurationProperties(prefix = "album")
public class AlbumProperties {

    /** 兼容配置：扫描根目录列表（也可通过 biz_scan_path 管理） */
    private List<String> scanPaths = new ArrayList<String>();

    /** 上传文件存储根目录 */
    private String uploadPath = "D:/uploadPath/album/upload";

    /** 缩略图缓存目录 */
    private String thumbPath = "D:/uploadPath/album/cache/thumb";

    /**
     * 视频浏览代理片缓存目录（与原片分离，不入库、不在相册列表展示）。
     * 例如 480p30.mp4，可随时删除后按需再生成。
     */
    private String proxyPath = "D:/uploadPath/album/cache/proxy";

    /**
     * 本地 3D 高斯重建产物根目录（jobs 子目录按 photoId）。
     * 例如 D:/uploadPath/album/cache/splat
     */
    private String splatPath = "D:/uploadPath/album/cache/splat";

    /** 本地文件访问根目录（资源映射） */
    private String localRoot = "D:/uploadPath/album";

    private Thumb thumb = new Thumb();

    private VideoProxy videoProxy = new VideoProxy();

    private SplatConfig splat = new SplatConfig();

    private MapConfig map = new MapConfig();

    private GpxConfig gpx = new GpxConfig();

    /** 无 EXIF/GPX 时的坐标兜底（默认不进主轨迹/地图） */
    private FallbackLocationConfig fallbackLocation = new FallbackLocationConfig();

    /** AI 地标识别（视觉模型 + 高德地理编码） */
    private AiLandmarkConfig aiLandmark = new AiLandmarkConfig();

    /** 照片出图质量打分（本地算法，合格才允许图生图） */
    private PhotoScoreConfig photoScore = new PhotoScoreConfig();

    /** 万相图生图 + 程序拼版出海报 */
    private PhotoDrawConfig photoDraw = new PhotoDrawConfig();

    /** 日记本简笔画贴纸（万相图生图 + 本地抠白底） */
    private JournalSketchConfig journalSketch = new JournalSketchConfig();

    /** 阿里云盘个人相册定时同步到本地，再走磁盘扫描入库 */
    private AliyunDriveConfig aliyunDrive = new AliyunDriveConfig();

    /**
     * ffmpeg 可执行文件绝对路径（可选）。
     * 也可通过环境变量 ALBUM_FFMPEG / ALBUM_FFPROBE 指定。
     */
    private String ffmpegPath = "";

    /** ffprobe 可执行文件绝对路径（可选） */
    private String ffprobePath = "";

    /** 磁盘扫描性能（大视频路径跳过 / 采样哈希 / 截帧） */
    private ScanConfig scan = new ScanConfig();

    @Data
    public static class ScanConfig {
        /**
         * 已入库且路径+大小未变时，跳过整文件 MD5（增量扫描大视频的关键路径）。
         */
        private boolean pathSizeSkip = true;
        /**
         * 超过该大小（字节）的媒体改用「头+中+尾」采样 MD5，避免 1～30GB 视频整文件读盘。
         * 默认 256MB；设为 0 表示始终整文件哈希。
         */
        private long sampleHashThresholdBytes = 256L * 1024 * 1024;
        /** 采样哈希每段读取长度（字节），默认 4MB */
        private long sampleHashChunkBytes = 4L * 1024 * 1024;
        /**
         * 扫描入库时，超过该大小的视频不截缩略图（ffmpeg 对超大文件也很慢）。
         * 默认 8GB（大疆 4K 常见 1～4GB）；设为 0 表示始终截帧。
         */
        private long skipVideoThumbAboveBytes = 8L * 1024 * 1024 * 1024;
        /** 扫描完成后后台补全无封面视频缩略图与 GPS */
        private boolean repairVideoThumbsOnScan = true;
        /** 并行 ffmpeg 截帧上限（按需 thumb / 补封面共用） */
        private int thumbFfmpegConcurrency = 2;
    }

    @Data
    public static class Thumb {
        private int smallWidth = 300;
        private int mediumWidth = 800;
        private int largeWidth = 1920;
    }

    @Data
    public static class VideoProxy {
        /** 同时转码任务数（家用机器建议 1） */
        private int concurrency = 1;
        /** 480p CRF，越大体积越小（外网流畅档） */
        private int crf480 = 28;
        /** 480p 峰值码率上限，如 1500k；空则不限 */
        private String maxrate480 = "1500k";
        /** 720p CRF，越大体积越小 */
        private int crf720 = 26;
        /** 1080p CRF */
        private int crf1080 = 23;
        /** x264 preset：ultrafast～veryslow */
        private String preset = "veryfast";
        /** 音频码率 */
        private String audioBitrate = "128k";
        /** 480p 音频码率（外网档更省带宽） */
        private String audioBitrate480 = "96k";
        /** 超过该大小（字节）才可能转码；0 表示不限制体积 */
        private long minBytes = 0L;
        /** 分辨率下限：宽≥minWidth 或 高≥minHeight（默认 1080p） */
        private int minWidth = 1920;
        private int minHeight = 1080;
        /** 源片帧率≥该值才可能转码（默认 30fps） */
        private int minFps = 30;
        /** 磁盘扫描完成后，对本次扫描到的视频自动排队转码 */
        private boolean enqueueOnScan = true;
        /**
         * 转码超时基准：每 GB 源文件允许的秒数（另有下限/上限）。
         * 大疆 4K120 软解很慢，默认偏宽松。
         */
        private long timeoutSecondsPerGb = 2400L;
        private long timeoutMinSeconds = 1800L;
        private long timeoutMaxSeconds = 43200L;
    }

    /**
     * 本机 3DGS。默认 autoAdapt=true：由 Worker 检测显卡自动选帧数/分辨率/splat 上限。
     * 真正训练在 splat-worker 脚本中执行，Java 只负责任务与状态。
     */
    @Data
    public static class SplatConfig {
        /** 总开关；关闭后前端只提示未启用 */
        private boolean enabled = true;
        /** 同时重建任务数（家用建议 1） */
        private int concurrency = 1;
        /**
         * 管线脚本绝对路径（推荐 PowerShell）。
         * 例：D:/work/学习/相册网站/splat-worker/run_pipeline.ps1
         */
        private String pipelineScript = "";
        /**
         * 长街景管线（VGGT-Long++），与传统 COLMAP+Brush 独立。
         * 例：D:/work/学习/相册网站/splat-worker/run_pipeline_street.ps1
         * 为空则回退到与 pipelineScript 同目录的 run_pipeline_street.ps1
         */
        private String streetPipelineScript = "";
        /** VGGT-Long++ 仓库根目录（含 weights/） */
        private String vggtRoot = "D:/tools/vggt-long-plus-plus";
        /** VGGT 所用 Python（建议 conda 环境 python.exe） */
        private String vggtPython = "";
        /** 覆盖默认低显存 yaml；空则用脚本内 configs/album_4060_8g.yaml */
        private String vggtConfig = "";
        /**
         * 长街景（VGGT）最低显存 MB。官方 checkpoint 峰值约 5.08GiB，
         * 默认 6144（6GB）以拦住 1050 Ti 4G；4060 8G 可通过。
         */
        private int streetMinVramMb = 6144;
        /** COLMAP 的 colmap.exe 绝对路径 */
        private String colmapPath = "";
        /** Brush CLI（brush.exe / brush_app.exe）绝对路径 */
        private String brushPath = "";
        /**
         * 按 nvidia-smi / WMI 自动适配抽帧与 Brush 参数。
         * 为 true 时下面各项传 0 表示交给脚本；非 0 则作为手动覆盖。
         */
        private boolean autoAdapt = true;
        /** COLMAP 设备：auto / cpu / gpu */
        private String colmapDevice = "auto";
        /** 抽帧目标数量；autoAdapt 下 0=自动 */
        private int targetFrames = 0;
        /** 抽帧长边像素；0=自动 */
        private int frameMaxSide = 0;
        /** Brush --max-splats；0=自动 */
        private int maxSplats = 0;
        /** Brush 训练步数；0=自动 */
        private int totalSteps = 0;
        /** Brush --max-resolution；0=自动 */
        private int maxResolution = 0;
        /**
         * 追加传给 Brush 的参数（空格分隔），用于兼容不同 CLI 版本。
         */
        private String brushExtraArgs = "";
        /** 单任务最长小时数，超时标记 failed */
        private long timeoutHours = 24;
    }

    @Data
    public static class MapConfig {
        private String type = "amap";
        private String webKey = "";
        private String jsKey = "";
        /**
         * 高德 JS API 安全密钥（控制台「安全密钥」securityJsCode）。
         * 新版 Key 在浏览器端加载 JSAPI 时常需要；未配置则仅用 jsKey。
         */
        private String securityJsCode = "";
        /** 火车/高铁是否优先用 OSM 铁路网贴轨 */
        private boolean osmRailwayEnabled = true;
        /** Overpass API 地址（主） */
        private String overpassUrl = "https://overpass-api.de/api/interpreter";
        /**
         * Overpass HTTPS 是否信任所有证书。
         * 本机 Java 信任库缺证书时会出现 PKIX path building failed，学习/内网环境建议 true。
         */
        private boolean overpassTrustAllSsl = true;
        /** Overpass 结果本地缓存目录（空则用 java.io.tmpdir/album-osm-cache） */
        private String osmCacheDir = "";
        /**
         * 中国 OSM PBF 路径（Geofabrik china-latest.osm.pbf）。
         * 存在时优先本地铁路索引，失败再回退公网 Overpass。
         */
        private String osmPbfPath = "D:/uploadPath/album/osm/china-latest.osm.pbf";
        /**
         * 预处理后的铁路索引（由 PBF 构建；空则默认与 PBF 同目录 china-railway-index.bin.gz）
         */
        private String osmRailwayIndexPath = "";
        /** 是否优先使用本地 PBF/索引（true=本地优先，false=仍打 Overpass） */
        private boolean osmPreferLocal = true;
        /**
         * OSM 贴轨允许的最大起终点直线距离（公里）。
         * 北京→苏州约 1050km；公网 Overpass 时代曾限制较紧，本地 PBF 可放大。
         */
        private double osmMaxSpanKm = 1600;
        /** 地铁模式单独上限（公里） */
        private double osmMaxSpanKmMetro = 120;
        /** 火车车次/时刻表 */
        private TrainConfig train = new TrainConfig();
    }

    @Data
    public static class TrainConfig {
        /** 是否启用第三方车次查询（关闭时仍可用手工经停） */
        private boolean enabled = true;
        /** juhe | none */
        private String provider = "juhe";
        private String apiKey = "";
        /** 站到站班次查询（聚合火车订票 query） */
        private String queryUrl = "https://apis.juhe.cn/fapigw/train/query";
        /** 按车次查经停（聚合经典 train/s，可选） */
        private String detailUrl = "https://apis.juhe.cn/train/s";
    }

    @Data
    public static class GpxConfig {
        /**
         * 媒体拍摄时间与最近 GPX 采样点的最大时间差（秒）。
         * 落在相邻采样点之间时优先按时间插值，不受此窗口限制（见 maxInterpGapSeconds）。
         */
        private int matchWindowSeconds = 10;
        /**
         * 将 GPX 时间（多为 UTC）平移到与 EXIF 本地时间对齐的小时数。
         * 中国常见为 8；若录制设备与照片时区已一致可设 0。
         */
        private int timeOffsetHours = 8;
        /**
         * 在 timeOffsetHours 之外的精细秒级平移（可正可负），用于校准设备钟差。
         * 总偏移 = hours*3600 + seconds。
         */
        private int timeOffsetSeconds = 0;
        /**
         * 是否用「带设备 GPS 且靠近 GPX」的媒体自动估计剩余钟差（秒级）。
         * 可修正手机与 GPS 记录仪之间的漂移。
         */
        private boolean autoClockSkew = true;
        /** 自动钟差绝对值上限（秒），超出则忽略估计值 */
        private int maxClockSkewSeconds = 900;
        /** 作为钟差锚点时，媒体 GPS 与最近 GPX 点的最大距离（米） */
        private double skewAnchorMaxMeters = 200;
        /**
         * 相邻 GPX 采样点时间间隔不超过该值（秒）时，按拍摄时间在两点间线性插值坐标。
         * 比「吸附到最近采样点」更贴近真实位置。
         */
        private int maxInterpGapSeconds = 120;
        /** 抽稀：相邻保留点最小间距（米）；0 表示不按距离抽稀，保留全部点 */
        private double simplifyMinMeters = 0;
        /** 单段折线最大点数；0 或负数表示不限制，保留全部点 */
        private int maxPathPoints = 0;
        /**
         * 已与启用 GPX 对应上的媒体不再写入照片轨，
         * 避免「贴合路网」在 GPX 覆盖段再画一条重复折线。
         */
        private boolean excludeMatchedFromPhotoTrack = true;
        /**
         * 照片轨排除：拍摄时间落在 GPX [start,end] 外扩该分钟数内，
         * 且设备 GPS 靠近轨迹时也排除（解决时区导致精匹配失败但仍在 GPX 附近的情况）。
         */
        private int excludeCoverPadMinutes = 60;
        /** 判定「靠近 GPX」的最大距离（米） */
        private double excludeNearTrackMeters = 300;
    }

    @Data
    public static class FallbackLocationConfig {
        /** 是否启用相册内权威 GPS 时间插值兜底 */
        private boolean enabled = true;
        /** 两端锚点最大时间跨度（小时），超过则不插值 */
        private int maxInterpGapHours = 24;
        /**
         * 两端锚点最大直线距离（公里）。超过则不跨段插值，避免同相册多景点（如天坛↔紫竹院）串线。
         */
        private double maxAnchorSpanKm = 8.0;
        /** 单侧外推最大距离（公里） */
        private double maxExtrapolateKm = 5.0;
        /** 仅一个锚点时，时间差在此分钟内可吸附到该点 */
        private int maxSnapGapMinutes = 30;
        /** 插值/外推允许的最大合理速度（km/h），用于抑制异常跳变 */
        private double maxReasonableSpeedKmh = 200.0;
        /**
         * 精修蓝色「区」点时：GPS 估计须落在区域中心此距离内（公里）才允许覆盖。
         * 同景点可细化；跨景点 GPS 不会把「区」吸走。
         */
        private double maxRefineRegionKm = 3.0;
        /** 默认地图是否包含兜底坐标（估计点需在地图标记并可微调） */
        private boolean includeInMap = true;
        /** 主轨迹是否包含兜底坐标（false=确认采纳后才进主轨迹） */
        private boolean includeInTrack = false;
    }

    @Data
    public static class AiLandmarkConfig {
        /** 是否启用 AI 地标识别 */
        private boolean enabled = true;
        /** OpenAI 兼容接口 Key（如通义 DashScope） */
        private String apiKey = "";
        /** 兼容模式 Base URL，默认通义 */
        private String baseUrl = "https://dashscope.aliyuncs.com/compatible-mode/v1";
        /** 多模态模型名 */
        private String model = "qwen-vl-plus";
        /** 单次请求最多识别张数（可多次点选识别；过大易超时/超免费额度） */
        private int maxSample = 40;
        /** 送检图最大边（像素） */
        private int maxImageWidth = 896;
        /**
         * AI/时间推算结果相对「区域粗定位中心」的最大偏离（公里）。
         * 景区级默认 0.45km，避免同城其它景点（地坛↔雍和宫/国子监）。
         */
        private double maxOffsetKm = 0.45;
        /** 按相册粗定位中心拉取周边 POI 白名单的半径（米） */
        private int poiRadiusMeters = 800;
        /** 白名单最多保留 POI 数 */
        private int poiMaxCount = 40;
        /** 同批识别多图投票：达到该票数则弱识别结果可吸附到该 POI */
        private int voteMinCount = 2;
        private int connectTimeoutMs = 15000;
        private int readTimeoutMs = 90000;
    }

    @Data
    public static class PhotoScoreConfig {
        /** 图生图最低分（0-100） */
        private int passScore = 70;
        /** 分析图最长边，越小越快 */
        private int analyzeWidth = 320;
        /** 短边低于该像素直接不及格 */
        private int minShortSide = 720;
    }

    @Data
    public static class PhotoDrawConfig {
        /** 是否启用 AI 出图 */
        private boolean enabled = true;
        /** 万相 API Key；空则复用 aiLandmark.apiKey */
        private String apiKey = "";
        /** 万相异步任务 API 根路径 */
        private String baseUrl = "https://dashscope.aliyuncs.com/api/v1";
        /** 图生图模型 */
        private String model = "wan2.5-i2i-preview";
        /** 反向提示词 */
        private String negativePrompt = "low quality, blurry, watermark, text, logo, distorted face";
        /** 送检参考图最长边 */
        private int maxInputEdge = 1280;
        private boolean promptExtend = true;
        private int connectTimeoutMs = 15000;
        private int readTimeoutMs = 120000;
        /** 轮询任务间隔 */
        private int pollIntervalMs = 2500;
        /** 轮询最大次数 */
        private int maxPollAttempts = 60;
        /** 成品 JPEG 质量 0~1，原图尺寸保存时建议 0.92+ */
        private float jpegQuality = 0.95f;
    }

    @Data
    public static class JournalSketchConfig {
        /** 是否启用日记简笔画 */
        private boolean enabled = true;
        /**
         * 生成通道：
         * local=本地铅笔简笔画（免费、看原图、无需 Key）；
         * siliconflow=硅基流动 Kolors 图生图（国产、官方标免费，需注册 Key）。
         */
        private String provider = "local";
        /** 硅基流动 API Key：https://cloud.siliconflow.cn */
        private String siliconflowApiKey = "";
        private String siliconflowBaseUrl = "https://api.siliconflow.cn/v1";
        /** 免费图生图模型（可图 Kolors） */
        private String siliconflowModel = "Kwai-Kolors/Kolors";
        /**
         * 正向提示词（siliconflow 使用；local 可忽略）。
         * 要求白底，便于本地抠成透明贴纸。
         */
        private String prompt = "Convert the photo into a hand-drawn field journal sketch like Red Dead Redemption 2 Arthur Morgan journal and Uncharted 4 diary drawings. Loose imperfect graphite and ink lines, cross-hatching shadows, simplified observational details, monochrome sepia brown-black ink. Subject only, isolated sticker, pure solid white background, no paper texture, no drop shadow, no frame, no text, no watermark.";
        private String negativePrompt = "photorealistic, color photo, smooth shading, 3d render, glossy, cluttered background, scenic backdrop, parchment paper texture, drop shadow, frame, border, text, watermark, logo, colorful";
        /** 输出尺寸，如 1024*1024 */
        private String size = "1024*1024";
        /** 送检参考图最长边 */
        private int maxInputEdge = 896;
        /** 送检 JPEG 质量 0~1 */
        private float inputJpegQuality = 0.72f;
        /** 兼容旧配置，硅基流动忽略 */
        private boolean promptExtend = false;
        /** 近白像素亮度阈值（0-255），高于此视为背景 */
        private int whiteThreshold = 238;
        /** 边缘软化宽度（亮度差） */
        private float edgeSoftness = 22f;
        /** 抠图后裁到不透明包围盒 */
        private boolean crop = true;
        /** 裁切外边距像素 */
        private int cropPadding = 8;
    }

    @Data
    public static class AliyunDriveConfig {
        /** 总开关；false 时定时任务直接跳过 */
        private boolean enabled = false;
        /**
         * 网页版 refresh_token（浏览器登录阿里云盘后获取）。
         * 刷新后会轮换，以数据库 biz_aliyun_drive_setting 为准。
         */
        private String refreshToken = "";
        /** 云盘个人相册名称（兼容旧配置；同步时改为实时列举全部相册） */
        private String remoteAlbumName = "";
        /** 云盘个人相册 ID（兼容旧配置） */
        private String remoteAlbumId = "";
        /** 本机下载父目录（各相册落到其子文件夹） */
        private String localPath = "F:/照片视频备份/平时拍照";
        /**
         * 兼容旧版：曾为「要同步的相册」白名单；现已改为 sync-all + excludedAlbums。
         */
        private List<com.sq.bus.domain.vo.RemoteAlbumItem> remoteAlbums = new ArrayList<com.sq.bus.domain.vo.RemoteAlbumItem>();
        /** 不同步的云盘相册（黑名单）；其余相册每次任务都会检测并增量下载 */
        private List<com.sq.bus.domain.vo.RemoteAlbumItem> excludedAlbums = new ArrayList<com.sq.bus.domain.vo.RemoteAlbumItem>();
        /**
         * 下载完成后触发扫描的 biz_scan_path.path_id。
         * 为空时按 localPath 匹配已启用的扫描目录。
         */
        private Long scanPathId;
        /** 同步成功后是否触发增量/全量扫描入库 */
        private boolean triggerScan = true;
        /** true=全量扫描，false=增量 */
        private boolean fullScan = false;
        /**
         * 已废弃：refresh_token 只存数据库，此字段忽略。
         */
        private String tokenFile = "";
        private int connectTimeoutMs = 15000;
        private int readTimeoutMs = 120000;
        /** 单文件下载超时（毫秒） */
        private int downloadTimeoutMs = 600000;
        /**
         * true=只下图片/视频（按扩展名+category）；false=相册内全部原文件都下（推荐，格式不限）。
         */
        private boolean mediaOnly = false;
        /**
         * 同时下载的文件数。开启分片后建议 2～3，避免总连接数过高。
         */
        private int downloadConcurrency = 2;
        /** 成功后记住的下载 Referer；空则默认 https://www.alipan.com/ */
        private String downloadReferer = "https://www.aliyundrive.com/";
        /**
         * 单文件内 Range 分片并行数（接近官方多连接加速）。
         * 总连接约 ≈ downloadConcurrency × chunkConcurrency。
         */
        private int chunkConcurrency = 8;
        /** 超过该大小才启用分片（字节）；小文件单连接更快 */
        private long multipartMinBytes = 2L * 1024 * 1024;
    }
}
