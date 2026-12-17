# Proxy Transport Acceptance Probe

这是一条维护者验证探针，用于复查 unknown-length proxy upload 的当前边界：

- HTTPS 目标默认采用一次 `chunked-stream` 挂载，不创建临时目录；
- 显式 `bufferUnknownLengthBodyToFile: true` 时保留临时文件重放；
- 显式 fallback 超过 `maxBufferedBodyBytes` 时返回本地 413；
- `TlsClientConfig` seam 的接入；
- 未配置 TLS 时保留明确失败路径。

在仓库根目录运行：

```bash
./manual/samples/proxy_transport_acceptance/probe.sh
```

脚本会构建项目并运行 `ProxyMiddlewareTestSuite` 与
`ProxyTransportAcceptanceTestSuite`。它不启动公开代理服务，也不证明外部代理、
证书链或任意 upstream 的生产互操作性。当前主机真实 stdx TLS 初始化仍受
`TlsContext.createContext` / unsafe-libcrypto abort 阻断，脚本不会把该 provider
问题伪装成 HTTPS wire 验收通过。
