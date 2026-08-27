# Client

## `RestClient` 的定位

Ignite 不只提供服务端入口，也提供内置客户端能力。

`RestClient` 的价值在于：

- 服务端和调用端可以共用一套更一致的语义
- 在业务仓里减少重复造一层 HTTP Client 封装
- 让重试、Hook、Cookie、加密请求、X509 校验这些常见需求有统一落点

如果你正在做：

- 服务端 + 调用端同仓开发
- 本地联调样例
- 首跑验证与快速回归
- 轻量工具服务或内部 SDK

那么这条能力会很顺手。

## 基础请求方法

`RestClient` 支持常见 HTTP 方法：

- `get`
- `post`
- `put`
- `patch`
- `delete`
- `head`
- `options`
- `postJson`
- `postForm`
- `postMultipart`
- `postEncryptedJson`

```cangjie
import ignite.client.*

let client = RestClient()
let resp = client.get("https://api.example.com/users")
println(resp.status)
println(resp.body())
resp.discard()
client.close()
```

## Builder 模式

当你需要比快捷方法更细的控制时，用 `request()` 进入 `RequestBuilder`。

```cangjie
let resp = client.request()
    .method("POST")
    .url("/users")
    .header("content-type", "application/json")
    .bodyJson(#"{"name":"ignite"}"#)
    .send()
```

Builder 模式适合这些场景：

- 需要动态拼查询参数
- 需要手动加多个 Header
- 需要对单次请求覆盖 Retry / X509 配置
- 需要在一条请求上补 Hook

## BaseURL 与默认 Header

如果服务地址相对固定，可以先在 client 上设定公共配置：

```cangjie
let client = RestClient(
        readTimeout: Duration.second * 15,
        writeTimeout: Duration.second * 15,
        poolSize: 10
    )
    .baseUrl("http://127.0.0.1:18080")
    .defaultHeader("x-service", "ignite-demo")
```

之后 `get("/ping")` 这类相对路径会自动拼到 `baseUrl` 上。

## JSON / Form / Multipart

### JSON

```cangjie
let resp = client.postJson("/echo-json", #"{"name":"ignite"}"#)
```

### Form

```cangjie
let fields = ArrayList<(String, String)>()
fields.add(("title", "learn ignite"))
let resp = client.postForm("/form", fields)
```

### Multipart

```cangjie
let fields = ArrayList<(String, String)>()
fields.add(("meta", "client-upload"))

let files = ArrayList<MultipartFile>()
files.add(MultipartFile(
    "file",
    "demo.txt",
    "text/plain",
    "ignite-multipart-demo".toArray()
))

let resp = client.postMultipart("/upload-multipart", fields, files)
```

如果你需要更灵活的写法，也可以用 `request().form(...)` 或 `request().multipart(...)`。

## Retry / Hook / Observe

Ignite 的客户端能力不只是“能发请求”。它还把常见的重试、Hook、观测字段收进了统一语义里。

### Retry

```cangjie
let client = RestClient().useRetry(ClientRetryConfig(
    enabled: true,
    maxAttempts: 3,
    idempotentOnly: true,
    baseDelayMs: 20,
    maxDelayMs: 120,
    jitterMs: 0
))
```

- 默认更适合幂等请求
- 单次请求可用 `request().retry(...)` 覆盖
- 不想重试时可用 `disableRetry()`
- 对配置为可重试的状态码，若响应带有合法的 `Retry-After` 整数
  delta-seconds 或 IMF-fixdate（RFC1123 的 `GMT` 形式），Ignite 会先排空
  该响应，再按“本地指数退避
  与服务端延迟取较大值”的结果重放；最终等待不会超过 `maxDelayMs`
- HTTP-date 按请求重试时的 UTC 系统时钟计算；过去日期视为零服务端延迟，
  超远未来日期仍由 `maxDelayMs` 截断；日期差在当前响应排空后计算，排空耗时
  不会被重复加到绝对日期等待中
- 非 GMT 日期、旧式 RFC850/asctime 日期、负数、浮点值与非法值不作为服务端
  延迟，仍按本地退避执行；Ignite 不承诺替主机同步系统时钟
- `Retry-After` 不会放宽现有幂等方法、最大尝试次数或 one-pass body 禁止重放
  的边界

### Request cancellation

当调用方已经放弃请求时，可以把一个线程安全、单向生效的 token 交给单次
`RequestBuilder`：

```cangjie
let token = ClientCancellationToken()

let future = spawn {
    client.request()
        .method("GET")
        .url("http://127.0.0.1:8080/work")
        .cancellation(token)
        .send()
}

// 由调用方在超时、上游断开或业务退出时触发
token.cancel()
```

- `cancel()` 是幂等的；token 一旦取消不会恢复，可被多个执行流安全读取
- 已取消的 token 会在 transport dispatch 前抛出
  `ClientCancellationException`，其 `phase` 为 `pre_dispatch`
- Ignite 自己持有的 `Retry-After` 和 transport-error backoff 等待会分片检查
  token；取消后不会继续 replay，异常 `phase` 为 `retry_wait`
- 取消会进入 client observe/error hook，稳定分类为
  `CANCELLED / client_cancelled / retryable=false / connectionConsumed=false`
- `withCancellation(token)` 是 `cancellation(token)` 的等价写法
- 当前契约不打断已经阻塞在底层的 connect/read/write；这些调用仍由既有
  read/write/transport timeout 收口。它也不是通用 task cancellation、OS
  signal 或 Native H2 multiplex stream cancellation

### Byte-range download resume validation

已有本地文件前缀、准备从确定的字节偏移继续下载时，可让单次请求同时发送
`Range` 与可选的 `If-Range`，并让 Ignite 校验服务端确实从同一偏移继续：

```cangjie
let response = client.request()
    .method("GET")
    .url("http://127.0.0.1:8080/artifact.bin")
    .resumeDownloadFrom(1048576, "\"artifact-etag-v3\"")
    .send()

// 只有通过 206 / Content-Range 起点校验后才会返回；调用方再自行追加
let continuation = response.bodyStream()
```

- offset 必须大于零，请求方法必须是 `GET`；方法会投影
  `Range: bytes=<offset>-`，双参数版本还会投影调用方提供的 `If-Range`
- `withDownloadResumeFrom(...)` 是同义写法
- Ignite 只接受一个合法的 `Content-Range: bytes start-end/total`，且状态必须
  是 `206`、`start` 必须精确等于请求 offset；忽略 Range 的 `200`、缺失/重复/
  非法 Content-Range 和起点不匹配都会失败
- 失败前会排空并结算当前响应，再抛出 `ClientDownloadResumeException`；observe
  分类为 `PROTOCOL / response_validate / resume_response_invalid / retryable=false`
- 这是响应安全校验，不是下载器：Ignite 不创建或追加文件，不发现 ETag/日期，
  不做 checksum、已有前缀校验、自动 reconnect、半途断线续传、multipart range
  或压缩表示协商；这些仍由调用方拥有

### Native H1 redirect policy

Native H1 默认仍会跟随最多 10 次同 scheme redirect，并在跨 origin 时移除
`Authorization`、proxy authorization、Cookie 与 Host。调用方需要收紧单次请求时，
可以显式附加策略：

```cangjie
let response = client.request()
    .method("GET")
    .url("http://127.0.0.1:8080/start")
    .redirectPolicy(ClientRedirectPolicy(
        maxHops: 2,
        allowCrossOrigin: false
    ))
    .send()
```

- `disableRedirects()` 会直接返回第一个 3xx 响应，不读取或跟随 `Location`
- `withRedirectPolicy(...)` 是 `redirectPolicy(...)` 的同义写法；`maxHops` 不能为负
- hop 上限或跨 origin 拒绝会先排空当前响应，再抛出
  `ClientRedirectPolicyException`；observe 分别给出
  `redirect_limit_exceeded` 或 `redirect_cross_origin_denied`，且
  `connectionConsumed=true`
- 显式策略当前只属于 Native H1。把它交给 stdx 或 Native H2 会在网络 I/O 前以
  `redirect_backend_unsupported` 拒绝，不会静默忽略
- 策略不放宽既有 scheme-change 拒绝，也不改变一次性 stream body 在 307/308
  replay 时的安全限制；它不是浏览器 redirect/cache/cookie policy

### Proxy policy

稳定的 stdx Client 会在没有显式策略时沿用 stdx 行为，从进程环境读取
`http_proxy` / `https_proxy`。生产环境如果不希望代理来源隐式变化，应在构造
`RestClient` 时明确选择代理或禁用代理：

```cangjie
let proxied = RestClient(
    httpProxy: "http://127.0.0.1:8080",
    httpsProxy: "http://127.0.0.1:8443"
)

let direct = RestClient(noProxy: true)
```

- `httpProxy` 只作用于 HTTP 目标，`httpsProxy` 只作用于 HTTPS 目标；地址格式
  由 stdx `ClientBuilder` 校验
- `noProxy: true` 不能与显式代理地址混用
- 未提供这三项时保留 stdx 的系统环境代理默认值；Ignite 不修改进程环境，也
  不另行解析 `NO_PROXY`
- 显式选择 Ignite Native H1/H2 时不会静默绕过同 scheme 的显式代理，而是在
  网络 I/O 前失败；Native backend 也不读取系统代理环境变量，Native
  proxy/CONNECT tunnelling 尚未提供
- 当前仓内真实 wire 证明覆盖 HTTP absolute-form 与 no-proxy direct-form；HTTPS
  CONNECT、代理认证和跨平台环境变量矩阵仍是后续边界

### Native cleartext endpoint override

当部署系统已经为一个逻辑主机选定明确端点、但本机 DNS 暂时不可用时，可以只
为 Ignite Native 明文 H1/H2 指定 TCP 建连主机，同时保留 URL 中的逻辑主机：

```cangjie
let client = RestClient(poolSize: 4)
    .allowExperimentalTransport()
    .preferTransportBackend("ignite-native-h1-client")
    .nativeHostOverride("orders.internal", "10.0.12.34")

let response = client.get("http://orders.internal:8080/health")
```

- TCP 连接会发往 `10.0.12.34:8080`，HTTP/1.1 `Host` 或 HTTP/2
  `:authority` 仍为 `orders.internal:8080`
- `request().nativeHostOverride(...)` 可覆盖 client 默认值；匹配按不区分大小写
  的完整逻辑 host 进行，`logicalHost` 参数只填写 host，不包含 scheme 或路径
- 连接池身份同时包含逻辑 origin 与显式 connect host，切换端点不会复用旧端点
  的空闲连接
- 该策略只对显式 Native cleartext H1/H2 生效；stdx 或 HTTPS 选择会在网络 I/O
  前失败，不会静默忽略配置
- 这不是系统 DNS resolver、TTL/cache、轮询、多地址 failover、IPv4/IPv6 选择或
  服务发现实现；Native TLS/SNI endpoint override 也尚未纳入本能力

### Hook

```cangjie
let client = RestClient()
    .onRequest({ req =>
        req.header("x-trace-id", "sample-trace-001")
    })
    .onError({ err =>
        println("[client:error] ${err.message}")
    })
```

公开能力里支持：

- `onRequest`
- `onResponse`
- `onError`

`RestClient` 和 `RequestBuilder` 都可以挂这三类 Hook。

### Observe

成功响应通常会附带这些头，方便本地联调或诊断：

- `x-ignite-observe-duration-ms`
- `x-ignite-observe-retry-count`
- `x-ignite-observe-error-class`
- `x-ignite-observe-fields`

## Cookie v2

如果你希望让客户端自动管理 Cookie，可以这样启用：

```cangjie
let client = RestClient().useCookies()
```

或者把外部 `CookieStore` 传进去：

```cangjie
let store = CookieStore()
let client = RestClient().useCookies(store)
```

当前公开口径里，Cookie 管理已覆盖这些常见维度：

- `domain`
- `path`
- `max-age`
- `secure`
- `httpOnly`
- `sameSite`
- 多条 `set-cookie`

## 加密请求

Ignite 的客户端支持加密 JSON 请求，但前提是你先提供客户端加密配置。

```cangjie
import ignite.api2
import std.collection.HashMap

func buildCryptoConfig(): api2.ClientCryptoConfig {
    let ring = HashMap<String, Array<UInt8>>()
    ring.add("k1", "0123456789abcdef0123456789abcdef".toArray())
    api2.ClientCryptoConfig(
        providerKind: api2.ClientCryptoProviderKind.StdxFallback,
        activeKid: "k1",
        keyRing: ring,
        aeadAlgorithm: "AES-256-GCM"
    )
}

let client = RestClient().useCrypto(buildCryptoConfig())
let resp = client.postEncryptedJson(
    "/secure-echo",
    #"{"scope":"client-demo"}"#,
    aad: "route:/secure-echo"
)
```

如果没有配置 `useCrypto(...)`，直接走加密请求会抛出明确错误，而不是静默降级。

## X509 校验入口

当前公开语义里，X509 校验是“客户端校验入口”，不是另一套隐藏监听栈。

```cangjie
client.useX509Verify(X509VerifyOption(
    enabled: true,
    requireHttps: true,
    expectedServerName: "api.example.com",
    pinnedSha256: ["sha256:your-pin"],
    hook: { ctx =>
        true
    }
))
```

你也可以在单次请求上覆盖：

- `request().x509Verify(option)`
- `request().disableX509Verify()`

如果目标地址不是 HTTPS，而你要求了 `requireHttps`，客户端会在发起网络请求前就给出失败。

## Native H1 HTTPS Preview

`RestClient` 默认 HTTPS 仍走稳定的 stdx Client。需要验证 Ignite 自研 H1
传输与 JinguiSSL Contract TLS1.3 时，必须显式提供信任材料：

```cangjie
import ignite.client.*
import ignite.native_tls.NativeTls13ClientConfig

let client = RestClient()
    .preferTransportBackend("ignite-native-h1-client")
    .useNativeTls(NativeTls13ClientConfig(
        trustAnchorsPemBundle,
        "api.example.com",
        alpnProtocols: ["http/1.1"]
    ))

let response = client.get("https://api.example.com/health")
println(response.status)
response.discard()
```

这条 Preview 会由 Ignite 持有 TCP socket，JinguiSSL Contract 负责 TLS1.3
握手推导、证书/hostname policy、client Finished 和 application-data record。
当前不自动读取系统 CA；完整消费可复用响应后，同源且信任策略完全一致的 H1
TLS 连接会进入有界连接池。提前关闭、错误、close-delimited 或
`Connection: close` 都会淘汰连接。H1 backend 协商到 `h2` 会明确失败，不会
偷偷降级为 H1 或 stdx。

## Native H2 HTTPS Preview

需要让现有 Native H2 HPACK、流控和 streamed-response lifecycle 运行在
TLS1.3 上时，显式选择 H2 backend 并只提供 `h2` ALPN：

```cangjie
let client = RestClient()
    .allowExperimentalTransport()
    .preferTransportBackend("ignite-native-h2-client")
    .useNativeTls(NativeTls13ClientConfig(
        trustAnchorsPemBundle,
        "api.example.com",
        alpnProtocols: ["h2"]
    ))

let response = client.get("https://api.example.com/health")
println(response.status)
response.discard()
```

这条路径不另造一套 H2 parser：TLS record 解密后的字节直接进入现有 Native
H2 Client 主电路。普通 `request().send()` 完整消费 streamed response lease 后，
同源且信任策略完全一致的 TLS H2 连接可顺序归池；提前关闭会发送 CANCEL 并
淘汰连接。普通入口仍是每连接一个公开 streamed response lease。

需要显式并发多路 lease 时，可以打开 Preview session：

```cangjie
let session = client.openNativeTlsH2Session(
    "https://api.example.com",
    maxConcurrentStreams: 8
)
try {
    let a = spawn {
        session.send(NativeH2BatchRequest("GET", "/a").deadline(Duration.second))
    }
    let b = spawn { session.send(NativeH2BatchRequest("GET", "/b")) }
    println(a.get(Duration.second * 5).body())
    println(b.get(Duration.second * 5).body())
} finally {
    session.close()
}
```

该 session 支持 buffered、精确长度和未知长度 one-pass request stream，以及显式
`NativeH2BatchRequest.deadline(Duration)` 的逐 stream deadline。deadline 到期只发送
该 stream 的 `RST_STREAM(CANCEL)`，兄弟 stream 和物理连接可继续复用。所有
stream 完整 settle 后连接才可归池；带活跃 lease 关闭会淘汰连接。幂等 buffered
请求可使用 `sendWithRetry(...)` 做 status replay；传入
`reconnectOnConnectionFailure: true` 时，idle session 还可在响应头前断传输后
退役旧 TLS 连接、重新握手并有界回放。one-pass body、非幂等方法、并发 lease
迁移、response-body recovery、redirect retry、production priority 与系统 CA
仍未提供。

## 响应读取与大包读取

`ClientResponse` 提供这些常见能力：

- `status` — HTTP 状态码
- `body()` — 等价于 `bodyBytes()`，返回缓存的响应体字节（可重复读取）
- `bodyBytes()` — 首次读取时缓存响应体到内存，之后可重复读取；若先调用了 `discard()` 再调用，返回空数组
- `bodyStream()` — 原始一次性流式读取（one-pass），不参与 `bodyBytes()` 缓存；只能消费一次，不可重放
- `json()` — 把 `bodyBytes()` 的结果解析为 JSON
- `header(name)` / `headerValues(name)` — 响应头访问，不受 body 读取影响
- `isOk()` / `isSuccess()` — 状态码快捷判断
- `discard()` — 排空响应体但不填充缓存；如需保留 body 内容，必须在 `discard()` 之前调用 `bodyBytes()` 或 `body()`

此外，响应对象还提供基于头部重放的结构化诊断（不依赖 body 读取）：

- `observeSnapshot()` — 从响应头回放出 `ClientObserveSnapshot`
- `transportTouchpoint()` — 从响应头回放出 `ClientTransportTouchpoint`

这些诊断方法仅解析响应头，不受 body 是否已读、是否 discard 的影响。

Native H1/H2 在内部以 Ignite 自有的扁平字段保存响应头；重复字段保持原顺序，
`header(name)` 大小写无关地读取首值，`headerValues(name)` 返回全部值。公开
`ClientResponse(HttpResponse)` 与 `headers` stdx 兼容面仍然保留，并且兼容对象上
已有的 raw-header 修改仍会被上述读取方法看到。这个兼容面不代表 proxy provider
或最终 stdx 依赖已经移除。

处理大响应时，建议走 `bodyStream()` 流式读取或用 `discard()` 及时排空，不要把所有请求都当成小 JSON 用 `bodyBytes()` 读完。

## 客户端 retained recovery 快照

`RestClient` 在以下字段保留最近一次发送请求的诊断快照（latest-send shared slot，非线程安全）：

- `lastClientObserveSnapshot()` — 最近一次请求在 client 侧保留的 observe 快照，成功/失败都可用
- `lastClientTransportTouchpoint()` — 最近一次请求在 client 侧保留的 transport 选择留痕，失败于响应前也能保留
- `clearRecoverySnapshots()` — 在下一轮 probe / retry / 诊断前显式清空 retained recovery，避免把上一轮结果误读成当前窗口

这三个方法的使用要点：

- 它们是 **latest-send shared slot**，不是每轮请求自动隔离的队列
- 同一 `RestClient` 实例不保证并发隔离：多线程发送时最近一次胜出
- 如果希望严格隔离每一轮诊断，在开始下一轮前先调一次 `clearRecoverySnapshots()`
- 响应侧的 `observeSnapshot()` / `transportTouchpoint()` 和 client 侧的 retained 字段不是互相替代的关系：

  - 响应侧 replay 适合「已经拿到了响应对象，从响应头回放结构化信息」
  - client 侧 retained 适合「请求在更早阶段失败了，或需要在一次长生命周期 client 上保留最后一跳诊断」

## 与服务端一体化演进的公开口径

Ignite 在 `0500` 阶段已经明确把 Client 视作公开能力的一部分，但这不等于“服务端和客户端以后永远强绑定”。

当前更准确的说法是：

- 它们正在沿同一套公开语义演进
- 常见联调、样例、首跑、自检场景已经能从这种一体化里受益
- 更深入的传输解耦与共享层工作，会在 `0600` 之后继续推进

如果你要先体验这部分，最好的起点是 [`manual/samples/client/README.md`](../samples/client/README.md)。
