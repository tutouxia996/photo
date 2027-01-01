package com.sq.core.config;

import com.sq.bus.config.AlbumProperties;
import com.sq.common.config.ProjectConfig;
import com.sq.common.constant.Constants;
import com.sq.framework.interceptor.RepeatSubmitInterceptor;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.http.CacheControl;
import org.springframework.web.cors.CorsConfiguration;
import org.springframework.web.cors.UrlBasedCorsConfigurationSource;
import org.springframework.web.filter.CorsFilter;
import org.springframework.web.servlet.config.annotation.InterceptorRegistry;
import org.springframework.web.servlet.config.annotation.ResourceHandlerRegistry;
import org.springframework.web.servlet.config.annotation.WebMvcConfigurer;
import org.springframework.web.servlet.resource.EncodedResourceResolver;
import org.springframework.web.servlet.resource.PathResourceResolver;

import java.util.concurrent.TimeUnit;

/**
 * 通用配置
 *
 * @author tzt
 */
@Configuration
public class ResourcesConfig implements WebMvcConfigurer {
    @Autowired
    private RepeatSubmitInterceptor repeatSubmitInterceptor;

    @Autowired
    private AlbumProperties albumProperties;

    @Override
    public void addResourceHandlers(ResourceHandlerRegistry registry) {
        /** 本地文件上传路径 */
        registry.addResourceHandler(Constants.RESOURCE_PREFIX + "/**")
                .addResourceLocations("file:" + ProjectConfig.getProfile() + "/");

        // 发版后 index.html 必须每次拉新版（否则会引用已删除的带 hash 资源，卡在登录加载页）
        registry.addResourceHandler("/index.html")
                .addResourceLocations("classpath:/static/")
                .setCacheControl(CacheControl.noStore().mustRevalidate())
                .resourceChain(true)
                .addResolver(new EncodedResourceResolver())
                .addResolver(new PathResourceResolver());
        // Vite 产物含 content hash + 旁路 .gz；按 Accept-Encoding 直出预压缩，省家里上行带宽
        registry.addResourceHandler("/assets/**")
                .addResourceLocations("classpath:/static/assets/")
                .setCacheControl(CacheControl.maxAge(30, TimeUnit.DAYS).cachePublic())
                .resourceChain(true)
                .addResolver(new EncodedResourceResolver())
                .addResolver(new PathResourceResolver());
        // 放映机音效等 public/sfx（若未打进 /assets）
        registry.addResourceHandler("/sfx/**")
                .addResourceLocations("classpath:/static/sfx/")
                .setCacheControl(CacheControl.maxAge(30, TimeUnit.DAYS).cachePublic());

        // 相册缩略图/原文件静态直出（网格用 thumb，避免每张图走 Java media 接口）
        CacheControl albumCache = CacheControl.maxAge(7, TimeUnit.DAYS).cachePublic();
        registry.addResourceHandler("/album/files/thumb/**")
                .addResourceLocations(toFileLocation(albumProperties.getThumbPath()))
                .setCacheControl(albumCache);
        // 视频浏览代理片（与原片分离；列表不扫此目录）
        registry.addResourceHandler("/album/files/proxy/**")
                .addResourceLocations(toFileLocation(albumProperties.getProxyPath()))
                .setCacheControl(albumCache);
        registry.addResourceHandler("/album/files/upload/**")
                .addResourceLocations(toFileLocation(albumProperties.getUploadPath()))
                .setCacheControl(albumCache);
        // 仿真书架封面/书脊（原文走鉴权 /bookshelf/book/{id}/content）
        registry.addResourceHandler("/album/files/bookshelf/**")
                .addResourceLocations(toFileLocation(albumProperties.getLocalRoot() + "/bookshelf"))
                .setCacheControl(albumCache);
    }

    private static String toFileLocation(String dir) {
        String path = dir == null ? "" : dir.replace('\\', '/');
        if (!path.endsWith("/")) {
            path = path + "/";
        }
        return "file:" + path;
    }

    /**
     * 自定义拦截规则
     */
    @Override
    public void addInterceptors(InterceptorRegistry registry) {
        registry.addInterceptor(repeatSubmitInterceptor).addPathPatterns("/**");
    }

    /**
     * 跨域配置
     */
    @Bean
    public CorsFilter corsFilter() {
        CorsConfiguration config = new CorsConfiguration();
        config.setAllowCredentials(true);
        // 设置访问源地址
        config.addAllowedOriginPattern("*");
        // 设置访问源请求头
        config.addAllowedHeader("*");
        // 设置访问源请求方法
        config.addAllowedMethod("*");
        // 有效期 1800秒
        config.setMaxAge(1800L);
        // 添加映射路径，拦截一切请求
        UrlBasedCorsConfigurationSource source = new UrlBasedCorsConfigurationSource();
        source.registerCorsConfiguration("/**", config);
        // 返回新的CorsFilter
        return new CorsFilter(source);
    }
}
