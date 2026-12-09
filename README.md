# 纹深（syncfifo）

同步队列器件观测台：波形仿真通过 ∧ 综合无锁存器 ∧ 读写对拍与满空灯位一致 ∧ 冲洗双档账账相符。

## 目录

- `rtl/` 器件与参数头（存储体、指针、灯位、冲洗捕获扫账、顶层）
- `tb/` 主激励 + 水位刻度激励 + A/B 冲洗双档夹具
- `scripts/` 仿真 / 综合 / 刻度 / 冲洗双档脚本
- `harness/` 合取门禁、日志解析与 `policies/flush_drop`、`policies/flush_capture` 两档契约
- `backend/` 控制面（只回摘要字段）
- `frontend/` 中文观测页
- `data/fixtures/` 水位真值、用例名与冲洗夹具真值
- `data/runs/` 运行日志、捕获账与 VCD（挂载卷）

## 冲洗双档

同一 A/B 冲洗夹具在同一冲洗沿上翻两档，外部命运必须完全相反：

- **弃置档** `harness/policies/flush_drop/`：冲洗当拍后主对拍队集变空，被冲字节不进任何交付账或捕获账。
- **倒出捕获档** `harness/policies/flush_capture/`：队集变空，原队字节按原序完整出现在 `flush_capture.account` 冲出捕获账。

```bash
sh scripts/run_flush_policies.sh   # 两档仿真 + 各自 TB 自检横幅
python3 -m harness.flush_policy    # 独立仲裁：相反性/原序完整/幽灵/ A-B 隔离/同沿钉选
```

冲洗沿由 `FLUSH_EDGE edge_cycle=` 钉在 `WAVE` 波形节选行上（两档 cycle 一致）；
冲洗沿同拍的幽灵写 `0xEE` 被 flush 优先级抑制，不得入账；甲队列冲洗不串乙队列的账。
冲洗是独立主链（`flush` 脉冲），不用 `rst_n` 复位语义顶替；半字拼装与坏字占位不在本题范围。

## 起栈

```bash
docker compose up -d --build
```

- 观测页 http://127.0.0.1:9800 （导航含「冲洗政策」页）
- 控制面 http://127.0.0.1:14800/api/health ；冲洗仲裁 `GET/POST /api/flush`

## 导航

器件一览 · 波形节选 · 冲洗政策 · 读写对拍 · 满空灯位 · 水位刻度 · 综合体检 · 合取总评 · 对照说明
