# Addon

## 项目结构

如果你想快速理解 Ignite 主仓公开布局，可以先按下面这张图看：

```text
ignite/
├── src/
│   ├── app.cj            # App 生命周期、路由注册、服务启停
│   ├── config.cj         # Config 配置对象
│   ├── ctx.cj            # 请求上下文与响应能力
│   ├── router.cj         # 路由匹配与组织
│   ├── swagger.cj        # OpenAPI / Swagger 输出
│   ├── ignitekit.cj      # IgniteKit 轻量资源映射
│   ├── middleware/       # 安全、治理、压缩、缓存、代理等中间件
│   ├── governance/       # audit、kmode、日志等级、脱敏等治理模块
│   └── client/           # RestClient、RequestBuilder、ClientResponse、CookieStore
├── manual/docs-md/       # 中文正文文档源稿
├── manual/docs-web/      # 网站文档呈现层占位
├── manual/samples/       # 可运行样例
├── CHANGELOG.MD          # 中文版本时间线
└── CHANGELOG-en.MD       # 英文版本时间线
```

## 支持平台矩阵

当前公开矩阵按实际证据分级。`cjpm.toml` 声明 target 只表示项目知道
如何描述该目标，不自动证明构建、测试、打包、安装或设备认证。IG0900
当前已验证支持范围包含 macOS arm64，以及 Cangjie 1.1.3 / stdx 1.1.3.1 下的 Windows 10 x64；其余 target 继续按各行证据分级。

| 系统 / 平台 | 架构 / target | 当前证据 | 边界 |
|:---|:---|:---:|:---|
| macOS | aarch64 / `aarch64-apple-darwin` | 本机已验证 | 当前开发主机可 build/test；不代表安装包认证 |
| macOS | x86_64 / `x86_64-apple-darwin` | IG0900 未列入已验证范围 | target 保留为实验；当前主机缺对应 stdx/runtime 资产 |
| Linux | x86_64 / `x86_64-unknown-linux-gnu` | 0.8.17 发布基线已构建；IG0900 未验证 | 精确 1.1.3 回放止于宿主容量，target 保留为实验，不构成当前支持承诺 |
| Linux | aarch64 / `aarch64-unknown-linux-gnu` | IG0900 未列入已验证范围 | target 保留为实验；当前主机缺对应 stdx/runtime 资产 |
| EulerOS | Taishan / x86_64 | IG0900 未列入已验证范围 | GNU/Linux target 复用不等于发行版认证 |
| Windows | x86_64 / `x86_64-w64-mingw32` | Windows 10 原生验证通过 | Cangjie 1.1.3 / stdx 1.1.3.1；1764 项全量测试及独立库文件消费者构建通过；不涵盖 Windows 11、ARM、安装包或无运行时应用认证 |
| OpenHarmony | aarch64 / `aarch64-linux-ohos` | IG0900 未列入已验证范围 | target 保留为实验；缺 OHOS SDK/sysroot、原生证据和下游应用所有者 |
| OpenHarmony | x86_64 | 当前不支持 | 未声明 target，也无当前通过声明 |
| HarmonyOS | arm64 应用集成 | IG0900 未列入已验证范围 | Ignite 是库；没有 HAP/HSP/HAR 下游应用、签名、安装或启动证据 |
| LoongArch | LoongArch64 | 当前不支持 / 规划中 | 当前无 target 与构建回执 |

“未列入已验证范围”不是永久排除；后续平台扩展可以在补齐原生
build/test、包投影/下游消费和环境回执后重新评估。签名、安装、启动与
设备回执只在下游应用集成确实适用时要求，`not-applicable` 不能写成已通过。

## 文档入口说明

当前公开文档层次建议按这个顺序理解：

1. 根 [`../../README.md`](../../README.md)
2. [`README.md`](README.md)
3. [`../samples/README.md`](../samples/README.md)
4. [`../../CHANGELOG.MD`](../../CHANGELOG.MD)

各自职责是：

- 根 README：门面与方向
- 根 README 里的 `Ignite 生态`：项目故事、公开展示与外部认知入口
- `docs-md`：正文与能力解释
- `samples`：可运行路径
- `CHANGELOG`：版本时间线

## 后续演进与参与方式

如果你准备参与 Ignite 的后续演进，当前公开建议是：

- 优先从文档、样例、公开回归与低风险能力补充开始
- 修改前先确认是公开能力、内部规划，还是历史归档内容
- 对公开文档保持节制，但也要让它好读、好懂、有辨识度

如果你是第一次参与，根 README + `Guide.md` + `manual/samples/README.md` 这三处通常足够你建立稳定上下文。
