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
如何描述该目标，不自动证明构建、测试、打包、安装或设备认证。

| 系统 / 平台 | 架构 / target | 当前证据 | 边界 |
|:---|:---|:---:|:---|
| macOS | aarch64 / `aarch64-apple-darwin` | 本机已验证 | 当前开发主机可 build/test；不代表安装包认证 |
| macOS | x86_64 / `x86_64-apple-darwin` | target 已声明，待回执 | 当前主机缺对应 stdx/runtime 资产 |
| Linux | x86_64 / `x86_64-unknown-linux-gnu` | 0.8.17 发布基线已构建 | IG0900 当前源码仍需 Linux 原生 build/test 与包投影消费回执 |
| Linux | aarch64 / `aarch64-unknown-linux-gnu` | target 已声明，待回执 | 当前主机缺对应 stdx/runtime 资产 |
| EulerOS | Taishan / x86_64 | 发行版回执待补 | 复用 GNU/Linux target，不等于已做发行版认证 |
| Windows | x86_64 / `x86_64-w64-mingw32` | target 已声明，待回执 | 当前主机缺对应 stdx/runtime 资产；仍需原生 build/test 与包消费回执 |
| OpenHarmony | aarch64 / `aarch64-linux-ohos` | target 已声明，待回执 | 仍需 OHOS SDK/sysroot、原生 build/test；设备回执属于下游应用集成 |
| OpenHarmony | x86_64 | 当前未声明 target | 无当前通过声明 |
| HarmonyOS | arm64 应用集成 | 打包/设备回执待补 | Ignite 是库；不宣称已生成、签名、安装或启动 HAP/HSP/HAR |
| LoongArch | LoongArch64 | 规划中 | 当前无 target 与构建回执 |

“待回执”只表示当前证据尚未闭合，不代表该平台被永久排除。Ignite 当前
是静态库；后续平台扩展必须补齐与声明强度相匹配的原生 build、test、
包投影/下游消费和环境回执。签名、安装、启动与设备回执只在下游应用
集成确实适用时要求，`not-applicable` 不能写成已通过。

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
