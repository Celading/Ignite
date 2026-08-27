# 测试分层、真实 Wire 清单与首失败留存

Ignite 的 `IG0900` 测试入口从两个最小层开始建立：先证明工程和测试代码能够独立编译，再运行当前完整的串行测试基线。它不是完整测试体系的终点，也不会把一次后续成功覆盖到先前失败之上。

## 快速使用

在项目根目录运行：

```bash
# Tier 0：独立构建 + src/tests 仅编译
./scripts/ci/run-tiered-tests.sh --tier 0

# Tier 1：当前 src/tests 全量串行基线
./scripts/ci/run-tiered-tests.sh --tier 1

# Tier 2：版本化清单中的真实 socket/wire suites
./scripts/ci/run-tiered-tests.sh --tier 2

# Tier 3：固定 h2spec v2.6.0 的完整 146-case profile
IGNITE_TEST_H2SPEC_BIN=/path/to/h2spec \
  ./scripts/ci/run-tiered-tests.sh --tier 3

# 顺序运行 Tier 0 和 Tier 1（默认行为）
./scripts/ci/run-tiered-tests.sh --tier all
```

默认结果写入 `${TMPDIR:-/tmp}/ignite-tiered-tests/<UTC>-<commit>-<pid>/`。
入口拒绝复用已存在的结果目录，每个阶段、每次尝试也使用独立的
`--target-dir`，避免把旧构建产物误报成冷目标验证。

## 原生平台回执

当 Tier 0/1 结果要进入平台矩阵时，使用平台回执入口绑定干净 Git
检查点、`cjpm.toml` target 和 `cjc -v` 的真实 native target：

```bash
./scripts/ci/run-platform-receipt.sh \
  --platform-id macos-arm64 \
  --expected-target aarch64-apple-darwin
```

入口会拒绝 dirty worktree、未声明 target 和 compiler-target mismatch，
然后调用 `run-tiered-tests.sh --tier all`，保留环境、命令、原始日志、
Tier 0/1 结果和 SHA-256。`COMPLETE` 只代表这个 checkpoint 在这个原生
target 上通过 build/test；结果会明确写出 package/install/device 未执行，
也不构成发行版认证、交叉编译认证或发布就绪。

## 结果合同

每次运行都会保留：

- `environment.txt`：Git 提交与状态、宿主、`cjc` / `cjpm` 版本以及必要的仓颉路径；
- `summary.tsv`：阶段、尝试序号、状态、退出码、耗时、target 与原始日志位置；
- `attempts/<stage>-<N>/`：可重放命令、原始日志与该次元数据；
- `targets/<stage>-<N>/`：该次尝试独占的构建目标目录；
- `first-failure/`：首次失败的命令、原始日志和元数据，只写一次；
- `COMPLETE` 或 `FAILED`：互斥的最终状态标记。

## 可分发源码包回执

任一已在 `cjpm.toml` 声明、并与当前 `cjc -v` 完全一致的原生 target
通过 build/test 回执后，可以从同一个干净 Git checkpoint 继续运行一键
源码包验收：

```bash
./scripts/ci/run-bundle-receipt.sh

# 按跟踪中的中心包 include/exclude 清单投影并验证依赖闭包
./scripts/ci/run-bundle-receipt.sh --projection center

# Linux x86_64 必须在 cjc 本身报告该 native target 的主机运行
./scripts/ci/run-bundle-receipt.sh \
  --platform-id linux-x86_64 \
  --expected-target x86_64-unknown-linux-gnu \
  --projection center
```

这个入口不会改写仓内 `cjpm.toml`。它先用 `git archive` 导出精确提交，
只在隔离副本中把 `jinguissl 0.7.7`、`seajson 1.5.1`、`lisi 0.1.14`
切成中心仓依赖，再由 HapCLI 执行 CJPM bundle 校验。只有显式传入
`--openssl-lib <path>` 时，入口才为 HapCLI 子进程启用有界 OpenSSL 环境
修复；Linux 等主机不会被默认 Homebrew 路径阻断。校验通过后，入口按
源码归档策略保留 `src` 的非测试实现，剔除
`src/tests`、`*_test.cj` 和 `*_internal_test.cj`，再检查
helper/target/test 残留、写入 SHA-256，最后解包并从独立最小项目通过
path dependency 构建一个 `App()` 消费者。非测试实现优先保证源码依赖
闭包。显式 `--projection center` 则严格应用仓内 package manifest 的排除
清单，产出独立的 `center-projection` 归档；只有这个归档解包后外部消费者
也能构建，结果才会写入 `center_manifest_dependency_closure=PASS`。

`COMPLETE` 只证明该提交在回执记录的原生 target 上通过包校验、受控源码
归档和解包后外部消费者构建；生成的消费者复用仓内该 target 的配置，
不会注入别的平台 stdx 路径。它不表示执行了中心仓上传、公开索引查询、
（源码模式下）中心 manifest 依赖闭包、安装、签名、设备启动或其他平台
认证。HapCLI 必须可用；只有 HapCLI 子进程确实需要显式动态库修复时才传
`--openssl-lib <path>`，并由回执记录该动作。

默认遇到首次失败就停止，不做隐式重试。需要观察偶发失败时，可以显式增加 clean-target 尝试并继续采样：

```bash
./scripts/ci/run-tiered-tests.sh \
  --tier all \
  --attempts 3 \
  --continue-after-failure
```

即使后续尝试通过，只要本轮出现过失败，最终状态仍是 `FAILED`，首次失败证据也不会被覆盖。这里称为 `clean-target`，不声称清空了宿主级依赖下载缓存或操作系统缓存。

## 当前层级边界

- Tier 0：`cjpm build` 与 `cjpm test --no-run src/tests`，各自使用独立 target；
- Tier 1：`cjpm test src/tests --parallel 1`，保留当前完整兼容基线；
- Tier 2：按 `scripts/ci/testing/tier2-socket-wire-suites.tsv` 逐条运行
  Native H1 server/client、Native H2 client/session、Native H1 WebSocket、
  accepted TLS response 和 proxy transport 六个真实 loopback/live-transport
  suite；同一次 attempt 复用一个独占 target，但每个 suite 单独保留命令、
  原始日志、元数据与状态；
- Tier 3：要求 `h2spec v2.6.0`，对当前 TLS/ALPN h2wire sample 运行
  无 section selector 的完整 profile（146 case）；保留精确工具版本、命令、
  server log、h2spec raw log、JUnit、状态以及 sticky first failure；缺工具或
  版本不匹配是显式失败；
- 尚未纳入本入口：浏览器、跨平台、故障注入、长稳与内存、基准等价性。

Tier 2 是有意收敛的真实 wire 验收清单，不等于所有含 socket 的测试，
也不等于完整协议一致性或生产就绪。Tier 3 是一个固定工具/profile 的
协议一致性观测面，不是浏览器、平台或生产证书。后续层必须各自建立
真实消费者和结果合同，不能因为较低层通过就被宣称已覆盖。为保持
HQ-0924 入口兼容，`--tier all` 仍只表示 Tier 0 加 Tier 1；Tier 2/3
必须显式选择。

## 入口自测

```bash
./scripts/ci/test-tiered-runner.sh
./scripts/ci/test-platform-receipt-runner.sh
./scripts/ci/test-bundle-receipt-runner.sh
```

自测使用仓内 mock 命令注入固定退出码，验证阶段、Tier 2 suite 和
Tier 3 h2spec 的首次失败不会丢失，也验证 Tier 3 complete profile 不会
泄漏 `generic` selector，缺工具不会误报通过。它只验证测试入口本身，
不替代真实 `cjpm` 或 h2spec 测试。源码包自测还会检查隔离依赖归一化、
归档残留策略、外部消费者依赖路径和失败回执；dirty 模式只能产生
`SELFTEST_COMPLETE`，不能伪装成正式验收。源码包自测同时覆盖 macOS 与
Linux target 配置投影、compiler mismatch、未声明 target，以及显式和
未请求 OpenSSL 子进程修复两种路径。
