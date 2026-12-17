# Advanced

## 自定义 Logger

如果默认日志输出不够，你可以自己实现 `Logger` 接口，再通过 `LoggerConfig` 注入到 `loggerMiddleware`。

```cangjie
public class MyLogger: Logger {
    public func log(msg: String) {
        println("[MyLogger] " + msg)
    }
}

let loggerConfig = LoggerConfig(logger: MyLogger())
app.use(loggerMiddleware(config: loggerConfig))
```

如果你需要结构化日志，也可以启用 JSON 行输出，把数据继续送到外部日志系统。

### `Socket is closed` 警告分类

如果日志里出现类似下面的 stdx 输出：

```text
WARN [HttpEngineConn1#readRequest] exception: ConnectionException: Socket is closed.
```

先不要直接把它当成 Ignite handler 失败。`HttpEngineConn1#readRequest` 不是 Ignite 源码符号，这类日志通常来自底层 `stdx.net.http` 读请求阶段。

| 场景 | 判断 | 建议 |
|------|------|------|
| 浏览器刷新、关闭标签页、keep-alive 连接被客户端回收 | 多数是良性噪声 | 只观察是否伴随业务失败 |
| 服务 reload / shutdown 时仍有连接在读 | 可预期竞态 | 和启动/停机时间线一起看 |
| 压测客户端主动 abort 或超时 | 压测侧行为 | 同步看客户端错误率和服务端成功响应数 |
| 同时出现请求丢失、响应中断、固定接口必现 | 可行动传输问题 | 保留完整请求、响应、协议、并发数、超时配置再开复现单 |

这份分类不是 stdx 日志级别修复；当前 0800 代码只提供诊断口径和明确的自研传输边界，不会在框架层静默吞掉未知传输异常。

### 开发期长窗口稳定性回执

维护者需要重复验证 Native H1、Native TLS H1/H2、Native H2 连接回收与
Client 故障路径时，可以使用带资源保护和阶段日志的时长控制器：

```bash
bash scripts/ci/run-long-window-stability-receipt.sh \
  --output-dir /tmp/ignite-stability-1h \
  --duration-seconds 3600 \
  --min-cycles 2
```

控制器只编译一次，之后重复执行完整四阶段循环；每 15 秒输出 heartbeat，
每个阶段仍实时输出 START/END。`INT`、`TERM` 与硬超时会清理活动子进程树，
分别留下 `ABORTED` 或 `TIMED_OUT` 回执，而不会留下一个伪 `COMPLETE`。
每轮原始回执、跨轮 settled RSS/FD/TCP/thread 趋势和 portable checksums 都会
保留。默认资源门会在可用内存或输出卷空间不足时于编译前拒绝运行。

这个入口适合维护者在当前开发机上做短窗复现；它不提供 Linux cgroup CPU
硬上限，不应直接作为共享云主机上的一小时执行入口。

### Linux 低压一小时稳定性回执

在真正的 Linux x86_64 主机上，需要限制持续压力时，使用专用的 fail-closed
控制器。输出目录必须是工作树外尚不存在的新目录，提交必须完全匹配且工作树
保持干净：

```bash
expected_head="$(git rev-parse HEAD)"
bash scripts/ci/run-linux-low-pressure-stability-receipt.sh \
  --output-dir /var/tmp/ignite-linux-low-pressure-1h \
  --expected-head "${expected_head}"
```

主机需要可委派且可写的 cgroup v2 父组，并已为子组启用 `cpu`、`memory`、
`pids` 和 `io` controller。控制器不会改写宿主机的父组策略，也不会在这些
条件缺失时退回裸跑。默认会使用可写的 cgroup v2 根；若宿主只委派了子树，
通过 `IGNITE_LOW_PRESSURE_CGROUP_PARENT` 指向该父组。父组不能直接承载当前
控制器进程，并且必须允许把受控 PID 迁入子组。控制器会在负载前用一个短命令
验证迁移、quota、`nice`、`ionice` 和整组结算，失败只会得到 `REFUSED`。
它还需要可写的 `/run/lock` 来取得固定的单实例锁。默认起始门要求至少 8 GiB
已分配内存、6 GiB 有效可用内存，以及源码卷和输出卷各 12 GiB 可用空间；
这些是保守执行条件，不是 Ignite 的最低运行配置。

除 Bash、Git 和仓颉工具链外，主机还必须提供 `setsid`、`nice`、`ionice`、
`flock`、`sha256sum`、`tee`、`curl`、`lsof`、`pgrep` 和 `ps`。它们与 `cjc`、
`cjpm`、控制器、编译 helper、循环 runner 和 probe 的 realpath/SHA-256 都会
写入回执，并在结束时重新核对。

该入口在一个受控编译阶段构建测试包和 H1 样例，并锁定该样例哈希；循环中只
复用这份输出卷内的预编译样例，不会按 heap 重编。随后开始 3600 秒稳定性
窗口。受控编译最多 1800 秒，每轮最多 300 秒；整个负载组的 `cpu.max` 不超过
已分配 CPU 的 50%，且最多使用
一个完整 CPU，同时使用 `nice 10` 和 idle I/O priority。每轮成功后会按该轮
活跃时长做等长 cooldown，所以不会持续满载。15 秒 heartbeat、2 秒资源采样、
内存/OOM/磁盘保护和 process-group+cgroup 整组清理贯穿执行。注意，编译发生
在 3600 秒窗口之前，完整命令的占用时间可能超过一小时；窗口最多允许 300 秒
结算 overrun。

终态只有四类：`REFUSED` 表示负载开始前的平台、容量或控制面条件不满足；
`RESOURCE_ABORT` 表示运行中的资源保护、超时、信号或整组结算触发；
`PRODUCT_FAILURE` 表示编译、完整循环、趋势或回执完整性失败；`COMPLETE` 才
表示本次冻结合同通过。四类都会尽力留下 `result.txt`、首个失败、资源快照和
`portable-checksums.sha256`，不得把前三类重标为产品回归或成功。`result.txt`
还汇总 cgroup CPU usage/throttling、memory peak、最低有效可用内存和逐层 OOM
增量，原始 `cpu.stat`、memory、PID、I/O 与 PSI 快照保留在 `telemetry/`。

`IGNITE_LOW_PRESSURE_TEST_MODE=1` 只供仓内确定性自测，终态是不可验收的
`SYNTHETIC_COMPLETE`，不能替代 Linux 回放。跨主机执行应使用维护者提供的
checksum-bound packet wrapper；不要在云机上临时改写这些环境变量或直接复制
一段松散命令。

一次短时 `COMPLETE` 只证明该主机、该提交和该时长内通过了既定门槛，不等于
多小时 soak、内存无泄漏、最低配置、跨平台稳定或性能排名。一次 Linux
`COMPLETE` 也不自动外推到其他云厂商或更小规格主机。

## WebSocket

Ignite 提供直接的 WebSocket 入口：

```cangjie
app.ws("/chat", { conn =>
    while (true) {
        let msg = conn.readMessage()
        if (msg.isClose) { break }
        if (msg.isText) {
            conn.writeText("Echo: ${msg.text()}")
        }
    }
    conn.close()
})
```

需要更大的入站消息时，显式给出边界：

```cangjie
app.ws(
    "/chat",
    WebSocketOptions(maxIncomingMessageBytes: 4 * 1024 * 1024),
    { conn =>
        let msg = conn.readMessage()
        if (msg.isText) { conn.writeText(msg.text()) }
    }
)
```

默认入站上限是 `1 MiB`。同一连接保持一个活动 `readMessage()`；多个 writer
可以并发调用，Ignite 会按完整帧串行写出。当前 Native 路径适合聊天室、实时
通知、设备控制面等 H1 场景，但不等同于 H2 extended CONNECT、WSS 或
permessage-deflate。

## SSE

如果你只是单向推送事件，SSE 往往比 WebSocket 更轻：

```cangjie
app.get("/events", { ctx =>
    let sse = ctx.sse()
    sse.sendRetry(3000)
    sse.sendHeartbeat("ready")
    sse.sendEvent(#"{"count":1}"#, event: "counter", id: "1")
})
```

当前这条公开面要诚实说明三点：

- Ignite 现在会给 SSE 路径补 `X-Accel-Buffering: no`，并提供最小 heartbeat comment helper，避免常见代理缓冲误导。
- 0800 的 `SseWriter`、`ResponseWriter` 和 `ResponseTransportOutputStream`
  已提供显式 flush 与幂等 response-close；close 后继续写入会失败，但 close
  不会接管或关闭物理连接。
- 在显式 Native H2 ServerEngine 下，公开 SSE 的每次 retry、comment/heartbeat
  与 event 写入都会经 connection/stream 双窗口送到 wire 后才返回；显式
  `close()` 会在 handler 返回前发送该响应的 END_STREAM，但不会关闭物理连接。
  自动 heartbeat 调度、断线重连与 Last-Event-ID 状态仍由应用负责。
- stdx compatibility backend 仍没有更强的公开 flush 原语；不要把上述 Native
  H2 wire 保证外推成所有后端的统一 drain 保证。

## 流式响应

对于边生成边输出的响应，可以直接拿到 writer：

```cangjie
app.get("/stream", { ctx =>
    let writer = ctx.writer()
    writer.writeString("chunk 1\n")
    writer.writeString("chunk 2\n")
    writer.writeString("chunk 3\n")
})
```

这里要把协议语义分清：

- `ctx.writer()` 表示“增量写响应体”，不是“强行给所有协议都套上 chunked”。
- HTTP/1.1 下，这条路径可以继续表现为 chunked 语义。
- HTTP/2 下，不能再发 `Transfer-Encoding`；Ignite 现在只在非 H2 路径补这个头。
- Ignite Native H2 App adapter 的直接 writer 已有 handler-time HEADERS、双窗口
  DATA 与显式 END_STREAM 的真实 wire 回归；
  `transportWriterWithTransform(...)` 的 write/flush/close-tail 也有同一路径
  的线级证明。
- `responseTransportTransformMiddleware(...)` 可让外层、内层中间件注册
  fresh transform factory，而 handler 使用普通 `transportWriter()`；响应按
  `inner -> outer -> transport` 展开，注册在首个 writer 打开后冻结。
- 这不等于现有压缩中间件、`writer()`、SSE、sendStream/JSON pull stream，
  或 stdx、自定义 carrier、TLS server 路径自动获得同样接入与证明。

## 静态文件

如果只是做简单静态目录映射，使用 `app.static(prefix, root)` 即可。

它适合：

- 文档附件
- 前端打包产物里的固定资源
- 管理页依赖的小体量静态文件

## `staticSpa`

当你需要“有文件就发文件，没有文件就回退 `index.html`”时，用 `staticSpa`：

```cangjie
app.staticSpa("/", "frontend/out", "index.html")
```

当前公开语义里要特别记住两点：

- 路径匹配顺序仍然遵循 Ignite 正常路由顺序，所以通常应把 `staticSpa` 放在较后面。
- 出于安全考虑，含 `..` 的路径不会被当作普通静态文件放行。

## IgniteKit

`IgniteKit` 适合把轻量 HTML / CSS / 动态页面资源从主业务路由里剥离出来：

```cangjie
let kit = IgniteKit(prefix: "/web")
_ = kit.css("/app.css", "body{font-family:monospace;}")
_ = kit.html("/index.html", "<h1>{{title}}</h1>", vars: [("title", "IgniteKit")])
_ = kit.dynamicHtml("/hello.html", { ctx =>
    let name = (ctx.queryFromUrl("name") ?? "ignite").trimAscii()
    kit.renderTemplate("<h1>Hello, {{name}}</h1>", vars: [("name", name)])
})
_ = kit.mount(app)
```

它适合：

- 运维页
- 管理后台小页面
- 快速验证 SSR 前的轻量页面
- 小体量动态资源映射

当前 `0500` 阶段里，IgniteKit 仍然留在 Ignite 主仓公开能力内，不在这一轮文档里提前展开拆包叙事。

## Swagger / OpenAPI

Swagger 是 `0500` 阶段非常重要的一条公开能力。

```cangjie
let app = App(config: Config(
    enableSwagger: true,
    swaggerPath: "/swagger",
    enablePrintSwaggerUrl: true,
    kmode: true
))
```

三个公开配置点要分清：

- `enableSwagger`：控制 Swagger UI 与 OpenAPI JSON 路由是否存在
- `swaggerPath`：同时控制 UI 路径与 `${swaggerPath}/json`
- `enablePrintSwaggerUrl`：只控制启动时是否打印 `Swagger UI: ...` 这一行

如果你给路由配置了 `RequestBodySpec`、`ResponseSpec`、`TestOption`，这些信息会进入 `InterfaceSpec` 和最终的 OpenAPI 输出。

当前公开边界还要记住：

- `x-ignite-test` 是接口元数据，不是生产自动化开关
- 运行态自检只在 `Config.kmode = true` 时生效
- 自检可通过 Header `x-ignite-test` 或 Query `__ignite_test` / `__igtest` 触发

## TLS / HTTPS

Ignite 现在支持 HTTPS，但公开文档要把边界说清楚。

```cangjie
let app = App(config: Config(
    tlsCertFile: "./cert.pem",
    tlsKeyFile: "./key.pem",
    enableTlsPrecheck: true
))

app.listen("0.0.0.0", 443)
```

当前公开主线是：

- 默认 HTTPS 路径仍以 `stdx` TLS 构造为准
- `enableTlsPrecheck` 默认开启，会先做 `jinguissl` 预检，再进入当前 TLS 构造路径；当前主线会把原始 PEM/DER key 包在一个轻量 `PrivateKey` wrapper 里交给 TLS native 层，避免在已知 runtime lane 上直接落回 `GeneralPrivateKey.describe()` 崩溃点
- `jinguissl` 当前不是默认 HTTPS 监听替代方案
- 如果你要更稳妥的生产接入，仍可优先考虑现有默认路径或在反向代理层完成 TLS 终结

IG0800 preview 中，明文 HTTP/1.1 默认使用 Ignite native H1；如需显式回滚
到 stdx server，新代码可设置 `serverBackendPolicy: ServerBackendPolicy.Stdx`，
旧的 `serverPreferredBackendHint: "stdx-default"` 仍保持兼容。native TLS
仍是实验入口，只有同时设置 `serverBackendPolicy: ServerBackendPolicy.NativeH1` 与
`allowExperimentalServerBackend: true` 才会启用，不能据此宣称浏览器级 TLS/H2
兼容已经完成。

运行中可通过 `app.serverRuntimeSnapshot()` 读取最终 backend、选择/降级原因和
cleartext Native H1 生命周期计数。该快照不会把 stdx、TLS 或 H2 的状态映射成
Native H1 指标；需要每请求 IoDriver 详细事件时再显式开启
`enableIoDriverRequestDiagnostics`，默认热路径只保留选择 backend、公开路径和
transfer shape 三个轻量字段。

显式 Native TLS `RestClient` 另有独立的池生命周期边界：默认 idle 上限为
`30s`，可用 `nativeTlsIdleTimeout(...)` 调整。`nativeTlsRuntimeSnapshot()`
分别给出 H1/H2 的 idle、opened、reused、returned、retired、expired 计数。
这能区分“连接正在复用”“因 idle 过期被淘汰”“调用 `close()` 后仍有 idle
连接”等问题，但不代表 server 侧 TLS/H2 指标、浏览器兼容或公开 H2 多路并发。
本地加固探针见
[`manual/samples/native_tls_pool_hardening`](../samples/native_tls_pool_hardening/README.md)。

部署时还要特别注意：

- 一次 `app.listen(addr, port)` 只对应一条监听器
- 如果你同时需要 HTTP 与 HTTPS，当前更推荐反向代理、两个实例，或参考 [`manual/samples/dualport`](../samples/README.md) 的验证思路，而不是假定框架会自动双端口编排

如果证书链没问题，开启 TLS 后服务端会协商 HTTP/2 ALPN；这属于当前默认路径的一部分，但不代表已经进入更激进的传输演进承诺。

## 优雅关闭与错误收口

Ignite 支持统一错误处理和关闭钩子：

```cangjie
app.onError({ ctx, err =>
    println("[Error] ${err.message}")
    ctx.status(500).json(#"{"error":"${err.message}"}"#)
})

app.onShutdown({
    println("Releasing resources...")
})
```

建议把这些钩子视作服务生命周期的一部分，而不是最后补丁：

- `onError` 负责统一错误语义
- `onShutdown` 负责资源释放与退出前清理

调用 `app.shutdown()` 时，支持分阶段关闭的内置 Native engine 会在执行
`onShutdown` hook **之前**先关闭 listener、停止接收新连接。hook 执行完成后才进入完整
的 request/connection drain；即使某个 hook 抛出异常，engine 的完整 `shutdown()` 仍会
在 `finally` 中执行，其余已登记 hook 仍按登记顺序各执行一次，全部 hook 完成后第一个
hook 异常继续向调用方传播。这样，单个失败的资源清理不会压掉后续独立清理，也不会让
实例继续接收新流量或跳过底层连接结算。engine 自身的 `shutdown()` 若失败，仍优先
暴露。并发或稍后重复调用 `shutdown()` 时，只有第一个调用者执行这些阶段；其他调用者
等待同一次结算并观察相同的成功或失败结果。shutdown 一旦开始，hook 集合即被冻结，
之后调用 `onShutdown(...)` 会被拒绝。当前不承诺在 shutdown hook 内递归调用
`app.shutdown()`。

当前实现该分阶段能力的是明文 Native H1、显式实验 Native TLS H1/H2 socket shell，
以及显式 cleartext Native H2 engine。明文 Native H1 与显式实验 Native TLS H1 会给
已经开始的 request turn 最多 5 秒完成当前响应；TLS H1 使用同一套
请求计数与结算语义，不会因为连接已加密就跳过当前 turn 的等待。尚未提交响应头时会
写入 `Connection: close`，响应头已经提交的 streaming turn 不能被追溯改写，但仍会在
当前 turn 结束后关闭物理连接并拒绝下一次 keep-alive 请求。空闲连接、超时未完成的
handler 和其他残留 accepted socket 随后会被强制关闭。监听任务会用有界窗口等待已
派发 connection turn 结算，因此调用方如果需要确认监听侧已经退出，应同时等待自己的
`app.listen(...)` 任务返回。这是 Native H1 当前请求排空，不覆盖默认 stdx HTTPS，
不是 HTTP/2 GOAWAY 合同，也不替部署层摘流。

`ServerEngineStopAcceptingProvider` 是给自定义 engine 的可选能力，不是新的强制
`ServerEngine` 要求。未实现该接口的 stdx 或自定义 engine 仍只遵循自己的
`shutdown()` 合同，Ignite 不会替它声明 pre-hook stop-accept。无论使用哪种 engine，
生产部署仍应先在负载均衡或服务发现层摘流；框架内 listener 关闭不等于外部流量编排
已经完成。

低层引擎接入方可以通过 `SocketServerEngineShell` 的
`acceptedConnectionShutdownDrainHook` 在停止 accept 与强制关闭 accepted socket
之间插入协议级 drain。该 hook 必须自行保持等待有界；即使 hook 抛出异常，引擎也会
在 `finally` 中继续强制关闭残留 socket。显式 hook 会接管默认 Native H1 request
等待阶段；只传普通 TLS/H2 runtime hook 不会隐式启用 H2 drain。

显式 `useExperimentalNativeTlsH2SocketServerEngine(app)` 路径会在关闭新 accept 后，
先发送 NO_ERROR GOAWAY，并给已经接收的 H2 stream 最多 5 秒完成窗口；超时后仍会
回到 accepted socket 强制结算。它不替部署层完成摘流，也不保证业务 handler 能在
窗口内结束；需要完整业务 drain 时，仍应先从负载均衡移除实例再调用 `shutdown()`。
