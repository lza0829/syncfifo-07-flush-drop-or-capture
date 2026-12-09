# 冲洗双档策略（flush policies）

同一套 A/B 双队列冲洗夹具 `tb/tb_flush_fixture.v`（真值见
`data/fixtures/flush_fixture.txt`），用编译宏翻出两档相反行为：

| 目录 | 档位 | 宏 | DUT 面 | 夹具后命运 | 日志 / 捕获账 |
| --- | --- | --- | --- | --- | --- |
| `flush_drop/` | 弃置 | `-DPOLICY_DROP` | `FLUSH_CAPTURE=0` + `flush_mode=0` | 冲洗当拍后队集变空，被冲字节彻底消失 | `data/runs/flush_drop.log` / `flush_drop.account` |
| `flush_capture/` | 倒出捕获 | `-DPOLICY_CAPTURE` | `FLUSH_CAPTURE=1` + `flush_mode=1` | 队集变空，原队字节按原序完整进入捕获账 | `data/runs/flush_capture.log` / `flush_capture.account` |

每个目录的 `policy.json` 是该档的机器可读契约（日志、账户、通过标记、对档、
合同条目），由 `harness/flush_policy.py` 加载并独立仲裁。

运行：

```bash
sh scripts/run_flush_policy.sh drop       # 单档
sh scripts/run_flush_policy.sh capture    # 单档
sh scripts/run_flush_policies.sh         # 两档连跑（run_sim.sh 也会调用）
python3 -m harness.flush_policy --run     # 跑两档并输出总评（不带 --run 只读现有日志）
```

仲裁要点：冲洗沿 `FLUSH_EDGE` 必须钉在同 cycle 的 `WAVE` 行上且两档同沿；
弃置档捕获账为空、被冲字节不得出现在任何交付账；捕获档账户与真值逐笔同序；
冲洗沿同拍写入的幽灵字节 `EE` 两档都不得入账；A/B 队列捕获账互不串字节。
这是冲洗主链（`sync_fifo.flush` → `fifo_ptr` 清零 + `fifo_capture` 扫账），
不使用 `rst_n`/中途复位语义顶替。
