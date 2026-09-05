# 中间件隔离、响应重放与原生连接上限

本文说明集中修复及发布分支兼容回迁后的行为与迁移要求。当前仍是 Preview；使用前应核对实际依赖的提交，已发布的 0.8.17 标签不会因开发分支变更自动获得修复。

## CSRF 与会话

`csrfMiddleware` 的写请求必须同时提供 Cookie token 和显式 `X-CSRF-Token`，两者必须相等，并且 token 只能成功消费一次。GET/HEAD/OPTIONS/TRACE 签发 token，模板可从 `ctx.getLocal("csrf_token")` 取得并交给客户端；后续写请求仍必须显式带 header，Cookie 单独存在不足以通过校验。

默认 token 存储键绑定 `session_id` 上下文，缺失时读取 `ignite_session` Cookie。使用会话认证时，将 `sessionMiddleware` 放在 CSRF 前面；自定义会话名或认证身份可通过 `CsrfConfig.sessionKeyGenerator` 提供已验证的稳定身份。没有会话身份时提供的是同 token 双重提交与服务端单次消费，不能将其描述成已绑定某个登录账户。跨域与 Cookie 域、Secure、SameSite 等部署策略仍应与应用认证设计一致。

`sessionMiddleware` 每次访问都原子检查会话存在性和服务器有效期，然后续期。定期清扫只负责回收；未知或过期 id 会换成服务器新生成的 id。Cookie 与服务器滑动有效期同步刷新。每次创建默认中间件使用独立 store；需要共享时显式传入同一实例。

```cangjie
let sessions = SessionStore()
app.use(sessionMiddleware(store: sessions))
app.use(csrfMiddleware())

// 在业务完成身份验证后，先轮换会话，再写入新权限。
// regenerateSession 不复制旧数据，并使旧 id 失效。
// 放在已经通过认证的登录成功分支内：
let onAuthenticated = { ctx: Ctx =>
    let id = regenerateSession(ctx, sessions)
    sessions.set(id, "role", "member")
    ctx.sendString("signed in")
}
```

上述回调只能由应用的认证成功分支调用。自定义 SessionStoreBackend 必须实现 `AtomicSessionStore.refreshIfFresh` 和 `invalidate`，保证并发访问与清理使用同一原子边界；否则中间件构造时拒绝。旧 `get/set/touch` 接口保留给存储消费者，但不能单独证明安全的会话访问。

## 响应缓存

默认缓存面向公共只读 GET；methods 可选择 GET/HEAD，其他方法、非空请求体及未知 body 大小的请求始终绕过。`Ctx.requestBodySize()` 返回传输层已知大小，None 不等于空；H2 DATA 即使没有 Content-Length 也会正确绕过，检查本身不消费请求流。默认键包含 method、完整请求 URL、Host、Accept、Accept-Encoding 与 Accept-Language，避免不同查询串复用一份响应。带身份、Cookie、条件请求或 Range 的请求绕过缓存；请求的 no-cache/no-store 也会绕过。自定义 keyGenerator 不关闭这些资格检查。

仅缓存可重放的 buffered 200 响应。private/no-store/no-cache、Set-Cookie、已提交响应和预编码 body 不入缓存；未知 Vary 字段也绕过。缓存保存响应状态与应用头，包括 Content-Type、ETag、Cache-Control；连接头和长度/framing 由当前传输重新生成。重复应用头保持重复值。

自定义 ResponseCacheStore 需实现 `ResponseCacheSnapshotStore.putResponse`，并在 getFresh 返回的 ResponseCacheValue 中保留完整 response。旧 body/contentType 构造器保留，缺少 snapshot 的记录不会被当作完整响应命中。请使用新 key 命名空间，避免将历史 body-only 记录视作已迁移。

`cacheControl` 配置仅在响应没有自己的 Cache-Control 时补齐；它不会覆盖业务的 private/no-store。只应为明确允许公共缓存的路由安装该中间件，应用自定义认证与多租户策略仍需要审查缓存范围。

## 幂等请求

默认作用于 POST/PUT/PATCH，读取 `X-Idempotency-Key`。没有 key 的请求按原流程执行；key 最长 256 字节。键空间区分 method、完整 URL、Host、会话/身份凭据及可选 `scopeGenerator`，经过认证中间件发布的 session_id/jwt_sub/api_key 用作稳定身份；没有该上下文时才退回原始凭据隔离，避免 CSRF Cookie 轮换破坏同一会话的重试。认证应在幂等中间件之前完成，scopeGenerator 可补充租户等应用边界。请求体与 Content-Type 形成指纹。存储键使用摘要，避免直接保留原始凭据和 body。

同键同请求第一次进入业务；同时到达的请求返回 `409` 和 `Retry-After: 1`，不重复执行。完成后，同键同请求重放原状态、应用响应头和 body；同键不同 body 返回 `409`。不同路由或身份不交叉重放。

默认 MemoryIdempotencyStore 最多保留 4096 个条目，可用 maxEntries 调整；满额且清理后仍无空间时返回 `503`。执行中的占位不会因 TTL 清扫被删除，TTL 从完成时计算。store 的互斥锁只保护状态转换，不在业务处理器执行期间持有。

自定义 IdempotencyStore 必须实现 `AtomicIdempotencyStore.tryBegin/complete/abandon`，跨实例共享存储时也必须保持原子性。tryBegin 的 IdempotencyStarted 携带独立 reservation，complete/abandon 必须核对该所有权 token；请求指纹相同不能代替占位所有权，否则旧请求清理会误删 TTL 到期后的新占位。旧 get/put 的单次线程安全不能替代整个操作的占位契约。缺少原子接口时，中间件构造阶段拒绝使用该 store。

当前重放针对 buffered 响应。已经提交的流式响应、处理器新增/修改 Set-Cookie 或带 Content-Encoding 的响应不保存；会话/CSRF 中间件在进入幂等处理前产生的刷新 Cookie 保留在当前请求，不从历史响应重放；处理器抛出异常或未产生可重放结果时释放占位，后续请求可以重新执行。应用若在失败前已产生外部副作用，必须通过数据库事务、唯一键或持久化幂等记录保证业务一致性。进程内中间件不承诺跨重启或跨进程的 exactly-once。

为了计算请求指纹，启用幂等的请求体会通过 Ctx 的 bodyLimit 缓冲并供处理器重读；大文件透传接口应采用业务自有的分块/上传 id 协议，不能把此功能当作零缓冲的流式上传去重。

## 路由与连接上限

参数值按最终命中的 Route 映射名称，GET `/user/:id` 和 POST `/user/:name` 可以共享树节点而保留各自参数名。`strictRouting=true` 区分 `/route` 与 `/route/`，可以分别注册；默认 false 保持合并行为。

`Config.concurrency` 是每个原生 listener 的活动 TCP 连接上限，必须大于零，包括握手中和 keep-alive 的连接。Native H1、Native TLS H1/H2 与显式 cleartext H2 在接受连接后、启动连接业务前执行原子准入；超额 socket 直接关闭，已有连接继续服务，关闭后归还容量。这不是 H2 stream 数量或业务 handler 数量上限，也不自动约束 stdx/custom engine。H2 每连接 stream 上限仍独立存在。显式 cleartext H2 engine 的 runtimeCounterSnapshot 本次提供连接计数，request/keep-alive 计数尚未接入，不应据其零值判断没有请求。

H2 在 overload/drain 拒绝新 stream 后仍消费其 HEADERS/CONTINUATION 的 HPACK 更新，并保留头块与解码大小限制；不调用被拒绝请求的业务处理器。后续有效 stream 或已接受 stream 的 trailers 可以继续引用连接动态表。

## 请求体内存范围

`requestBody()` / `saveBodyToFile()` 可避免调用者再通过 bodyBytes 显式建立完整 Ctx 缓存，但当前 Native H1/H2 在派发 handler 前已经缓冲入站 body。因此大请求仍受 bodyLimit 和并发连接/请求带来的内存放大影响；本次不承诺 socket 到文件的端到端零缓冲输入。响应流和客户端请求流有各自独立的支持范围。

## 验证入口

新增行为由 MiddlewareSecurityIsolationTestSuite、AuditRepairWireTestSuite 和 NativeH2RuntimeInternalTestSuite 的拒绝恢复用例覆盖，并与原有中间件 store、流式提交和全串行测试一起运行。构建、定向测试、完整串行回归与平台/发布验收分别记账，不把其中一种通过替代其他阶段。

`App.handleForTest` 对相对路径默认使用稳定的逻辑 Host `localhost`，实际 loopback 端口仍由测试入口分配；传入 Host header 或绝对 URL 时保留显式 authority。这样多次测试请求可以验证同一应用的缓存与幂等语义，同时仍可构造跨 Host 隔离测试。

0800 兼容回迁保留该线现有的串行 Native TLS 接入结构，只增加连接登记与释放，不引入 NEXT 的完整 drain/single-flight shutdown 架构。shutdown hook 异常不会阻止后续 hook 与 engine 关闭；优先返回 engine 关闭异常，否则返回首个 hook 异常。
