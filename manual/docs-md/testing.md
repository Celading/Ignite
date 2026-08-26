# 测试分层与首失败留存

Ignite 的 `IG0900` 测试入口从两个最小层开始建立：先证明工程和测试代码能够独立编译，再运行当前完整的串行测试基线。它不是完整测试体系的终点，也不会把一次后续成功覆盖到先前失败之上。

## 快速使用

在项目根目录运行：

```bash
# Tier 0：独立构建 + src/tests 仅编译
./scripts/ci/run-tiered-tests.sh --tier 0

# Tier 1：当前 src/tests 全量串行基线
./scripts/ci/run-tiered-tests.sh --tier 1

# 顺序运行 Tier 0 和 Tier 1（默认行为）
./scripts/ci/run-tiered-tests.sh --tier all
```

默认结果写入 `/private/tmp/ignite-tiered-tests/<UTC>-<commit>-<pid>/`。入口拒绝复用已存在的结果目录，每个阶段、每次尝试也使用独立的 `--target-dir`，避免把旧构建产物误报成冷目标验证。

## 结果合同

每次运行都会保留：

- `environment.txt`：Git 提交与状态、宿主、`cjc` / `cjpm` 版本以及必要的仓颉路径；
- `summary.tsv`：阶段、尝试序号、状态、退出码、耗时、target 与原始日志位置；
- `attempts/<stage>-<N>/`：可重放命令、原始日志与该次元数据；
- `targets/<stage>-<N>/`：该次尝试独占的构建目标目录；
- `first-failure/`：首次失败的命令、原始日志和元数据，只写一次；
- `COMPLETE` 或 `FAILED`：互斥的最终状态标记。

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
- 尚未纳入本入口：真实 socket/wire 集成、H2spec、浏览器、跨平台、故障注入、长稳与内存、基准等价性。

这些后续层必须各自建立真实消费者和结果合同，不能因为 Tier 0/1 通过就被宣称已覆盖。

## 入口自测

```bash
./scripts/ci/test-tiered-runner.sh
```

自测使用仓内 mock 命令注入固定退出码，验证首次失败不会丢失，并验证成功路径的每个阶段/尝试都有独占 target。它只验证测试入口本身，不替代真实 `cjpm` 测试。
