# Runtime 改进计划

> 版本:0.2(2026-07-27)
> 建议路径:`/opt/Runtime/docs/IMPROVEMENT_PLAN.md`
> 基线:`docker-compose.yaml`(name: runtime)、`bin/runtime-doctor.sh`、Runtime `NETWORK_TOPOLOGY.md` 0.2、host `/opt/NETWORK_TOPOLOGY.md`(07-21 快照)
> 关联:`docs/CONTAINER_LOG_CONTRACT.md` · `docs/COMPATIBILITY.md` · ADR 0001
>
> **v0.1 → v0.2 变更**:撤回网络外置(原 P5 网络段与 D2 窗口,设计 §3.1/3.2/§9 的产权划分成立);P6 热插拔载体改为 Compose profiles(遵循 §9);新增 D4(general-webhook 供应链);conformance 依据 §6 落定,撤销"欠 proxy 实现"未知项;F 表按设计文档修订;Phase 0 增第⑥条。

## 0. 原则与定位

**一条改进,只有落成以下三者之一的失败条件,才算完成:**

1. `runtime-doctor.sh`(预检)或 `runtime-doctor.sh --live`(运行态)的 `die`;
2. `runtime-compose-policy.py` 的策略拒绝;
3. CI 的红灯。

文档更新是副产品,不是验收物。

**本计划与设计文档的关系**:多数条目是实现 NETWORK_TOPOLOGY 0.2 已声明但未落地的部分——`--live` 实现 §13 结尾承认缺失的 canary 层,P4 实现 §14 点名的外部 heartbeat,P1 保住 §11 依赖的固定 source 检查。少数条目修 doctor 实现缺陷。凡与设计冲突处,以设计为准并注明。

范围:Runtime 仓库、components/general-webhook(公共仓库,经 submodule 消费)与两台主机(tokyo = fluent-bit,另一台 = Vector)。业务侧并行事项(GHCR 迁移、DOCKER-USER、TLS)只挂验收断言。

## 1. 事实表(v0.2 修订)

| # | 事实 | 判定 | 去向 |
| --- | --- | --- | --- |
| F1 | fluent-bit 是 ADR 0001 时代的正式部署;仓库设计前进到 0.2(仅契约),主机停在上一版。host 文档"东京 Fluent Bit 以 ADR 0001 为准"、镜像 tag 07-21 晚于设计 0.2(07-18)、compose 头注释三者互证 | **版本偏斜,非事故**。§13.10/#11 是 compose/本地文件视角,结构性看不见主机层旧部署 | P0 ②③ 确认;P6 收编或退役 |
| F2 | 持续监控不覆盖 DockerRootDir/rootfs 磁盘 —— §8.1 已自认("持续 monitor 不替代 Doctor 一次性检查") | 已知缺口,待填 | P4 fsprobe |
| F3 | 三服务同时声明 `build:` 与 `image:`;webhook 为公共仓库本地构建 | gitlink 钉住了源码,**无任何机制把运行中的镜像绑回 gitlink**;本地构建输入浮动 | P5 / D4 |
| F4 | `docker-observe` 的 Internal 位既不在 policy 也不在 doctor 断言中 | 产权划分本身成立(§3.1/3.2 + §9),撤回外置建议;只补断言 | P2 / P5 |
| F5 | `docker.sock:ro` 不限制 API 方法 | §5 已文档化,已知项。真实边界 = proxy allowlist(§6) | P2 conformance 验证之 |
| F6 | compose 未挂载 `local/general-webhook.yaml` | 配置要么烘进镜像(与"生产无 build"冲突)要么另有路径;doctor 校验的文件与容器实际读的可能不是同一份 | P0 ⑤;P5 配置出像 |
| F7 | 设计 0.2 §6:inspect 投影仅状态/限额/三 label;host 文档:投影"保留 LogPath" | 运行中的 proxy 很可能是 ADR 0001 时代构建 —— 镜像溯源缺口的现场实例 | P0 ⑥ 判代;D4 |

保持不动:`read_only` + `cap_drop: ALL` + nnp + 非 root + `pids_limit` + `memswap=mem` + json-file 轮转 + `name: runtime` + gitlink 三方对账 + `.env` 无 source 解析。后续改动不得回退。

## 2. Phase 0 —— 排查(今天,约 1 小时)

全部只读,按序执行;②③⑥ 的结果决定 P6 与 D4 分支。同时通读 ADR 0001 全文,确认 tokyo 现状的授权边界与退出条件。

```bash
cd /opt/Runtime

# ① doctor 是否真的在门禁位上(含 `not intext` 语法疑点)
bash -n bin/runtime-doctor.sh && ./bin/runtime-doctor.sh; echo "exit=$?"

# ② fluent-bit 的出身:旧 compose / 另一份 compose / 手工 run,标签一查便知
docker inspect runtime-fluent-bit --format '
project={{index .Config.Labels "com.docker.compose.project"}}
service={{index .Config.Labels "com.docker.compose.service"}}
workdir={{index .Config.Labels "com.docker.compose.project.working_dir"}}
mounts={{range .Mounts}}{{.Source}} {{end}}
networks={{range $k, $_ := .NetworkSettings.Networks}}{{$k}} {{end}}'

# ③ 这五天它到底发成没发成(两侧对照)
docker logs --since 120h runtime-fluent-bit 2>&1 \
  | grep -Ei 'error|warn|retry|40[0-9]|50[0-9]' | tail -20
docker logs --since 120h runtime-general-webhook 2>&1 \
  | grep -Ei 'container-log|unknown|404|403|reject' | tail -20

# ④ local 配置里 container-log 的键序(正则绕过判定)
grep -n -B2 -A2 'container-log' local/general-webhook.yaml \
  || echo "local 配置无 container-log"

# ⑤ webhook 配置从哪来(烘进镜像还是挂载)—— F6 裁决
docker inspect runtime-general-webhook \
  --format 'cmd={{json .Config.Cmd}} entry={{json .Config.Entrypoint}}
mounts={{range .Mounts}}{{.Source}} -> {{.Destination}}; {{end}}'

# ⑥ 运行中的 proxy 是哪个时代:投影里有无 LogPath —— F7 裁决
IMG="$(grep -oP '^STATUS_MONITOR_IMAGE=\K.*' .env)"
docker run --rm --network docker-observe --entrypoint wget "$IMG" \
  -qO- http://docker-api-proxy:2375/containers/runtime-general-webhook/json \
  | grep -c '"LogPath"'
# 0 = 0.2 投影;≥1 = ADR 0001 时代构建仍在运行
```

②/③ 结果分支:

| 结果 | 处置 |
| --- | --- |
| ADR 0001 部署且 ③ 显示持续被拒 | 停用(想验尸先 `stop` 不 `rm`):零产出还占两个隔离平面。日志能力等 P6 以 profile 形态回归 |
| ADR 0001 部署且 ③ 显示**发送成功** | 现网依赖一条 0.2 视角下未认证的链路。不立刻拆:先落 P3 出口白名单兜住,P6 时平滑切换 |
| 属于另一份现行 compose | 该 compose 纳入 policy 扫描与 live spec |

另:把 `bin/runtime-compose-policy.py` 拿出来对照 §13.8–10 盘点覆盖率 —— P2 静态项可能已有一半,避免重复建设。

## 3. Phase 1 —— doctor 修复(1–2 天)

锚点:§11 明文"不得作为未经评审的 local/ 临时扩展绕过 Doctor 的固定 source 检查"——该保证目前建立在一条可被键序绕过的正则上。

| 动作 | 说明 |
| --- | --- |
| sources 检查改真 YAML 解析 | 现正则要求 `name:` 为序列项首键,`- type:` 在前即隐身;且全文扫描会误伤未来 targets/routes 的 `- name:`。替换见附录 A |
| hardened 检查升级为语义断言 | `retain_payload` 必须布尔 `false`;`url_allowlist` 非空且仅 Telegram 域。注释行不再蒙混 |
| 修 `not intext` | 若 ① 证实文件确有此错,同时回答"doctor 是否被绕过部署"—— 把 doctor 塞回唯一部署入口(P5 deploy 脚本) |
| Debian 门改豁免制 | `VERSION_ID != 12`:`RUNTIME_ALLOW_UNCERTIFIED_OS=1` 则 warn 并记入心跳,否则 die。新主机默认 Debian 13,硬拒与扩容目标冲突 |
| os-release 改 grep 取值 | 脚本承诺 never source,`check_debian12` 破了例 |
| 输出 config 指纹 | `docker compose config --format json` 的 sha256 写入 `.doctor.stamp`(附时间戳),P5 deploy 核验,消 TOCTOU |
| 新增依赖 | `python3 -c 'import yaml'` 等价检查(Debian:`apt install python3-yaml`) |

**验收(负向用例进 `tests/doctor/`):** 键序颠倒的 `container-log` 注入 → FAIL;`# retain_payload: false` 注释形态 → FAIL;`VERSION_ID=13` 无豁免 → FAIL、有豁免 → WARN 且心跳可见。

## 4. Phase 2 —— `--live` 与 proxy conformance(2–3 天)

定位:实现 §13 结尾承认缺失的 canary 层,并把 §13.10 的意图("当前不运行日志采集")从 compose 视角扩展到主机视角。数据源为 `topology.yaml`(附录 B)。

1. **三平面双向成员 diff** —— 缺了报,多了也报(F1 即"多了"的活例);
2. **Internal 位断言补全** —— `docker-observe`(F4);policy 同时对 compose JSON 断言 `internal: true`,预检/运行态双覆盖;
3. **docker.sock 持有者全量枚举** —— 白名单仅 proxy;正则同时覆盖 `/run` 与 `/var/run`,即 §13.9 点名的旁路(附录 C);
4. **主动出网探针** —— `monitor-internal` / `docker-observe` 必须探不通,`runtime-egress` 必须探得通;探针容器 `runtime-probe-*` 前缀,diff 排除(附录 C);
5. **DOCKER-USER 断言** —— 需 root,`sudo -n` 不可用降级 WARN;
6. **proxy conformance** —— §6 即规格,从 `docker-observe` 内打矩阵:

| 请求 | 期望 |
| --- | --- |
| GET/HEAD `/_ping` `/version` `/info` `/containers/json` `/containers/{id}/json` `/containers/{id}/stats` `/events` | 200 |
| POST/PUT/PATCH/DELETE 任意路径;`/containers/{id}/exec`;`/build`;`/images/*` `/volumes/*` `/networks/*` `/plugins/*` `/swarm/*` | 拒绝 |
| `/containers/{id}/json` 响应体 | **不含** `Env` `Cmd` `Mounts`;按 0.2 亦不含 `LogPath`(附录 C 投影断言) |
| GET `/containers/{id}/logs` | P6 前:拒绝(不在 allowlist);P6 若走 proxy 路径:仅 label 容器 200,无 label 拒绝 |

**验收:** 手工 `docker network connect monitor-internal <任意容器>` → live FAIL,disconnect → PASS;conformance 全绿;每次 allowlist 变更按 §6 纪律附带正向 + 负向 + 可达性 + GID 四类验证。

## 5. Phase 3 —— 出口治理(1–2 天,上游化到公共 general-webhook)

不等日志源启用先落框架 —— 出口是唯一对两台异构主机同时生效的机制,也是 P6 前置。

**因为 general-webhook 是多方公共项目,此功能做成通用能力**:逐 source 的字段白名单、脱敏 pattern、丢弃计数器;Runtime 只在配置里实例化。不把 Runtime 特化写进公共代码。

```yaml
# Runtime 侧实例化(具体路径按公共仓库 schema 对齐)
log_policy:
  mode: allowlist            # 语义硬编码 allowlist,不提供 denylist
  services: []               # 启用 container-log 前必须显式填写
  on_reject: drop_and_count
redaction:
  patterns:
    - 'sk-[A-Za-z0-9]{16,}'
    - '(?i)bearer\s+\S+'
    - '\b[0-9a-f]{32,}\b'
```

- 与 §9.6 的 adapter 入队前脱敏构成两层:adapter 层是尽力而为,webhook 出口层是强制;
- 丢弃计数进心跳,形如 `dropped: container-log × 37 (postgres, foo)` —— 常态 0,非零即信号;
- doctor(P1 解析器)联动断言:sources 含 `container-log` ⇒ `log_policy.services` 非空;
- 流程:公共仓库提交 → bump gitlink → 更新 COMPATIBILITY 哈希;现有三方对账会强制这条链。

**验收:** `service=postgres` 伪事件 → 丢弃、计数 +1、Telegram 无消息;`service=edge-nginx`(入名单后)→ 送达且密钥形态已打码。

## 6. Phase 4 —— 心跳与盲区(1 天)

定位:实现 §14 自己要求的"独立于本机的外部 heartbeat"。

- **每日心跳**:cron 执行 `runtime-doctor.sh --live --report`,摘要 POST 至新 source `runtime-heartbeat` —— 该 source 按 §11 纪律新增(独立 token、schema、限流),允许集与 doctor、COMPATIBILITY 同一提交演进。消息含:live 结果、出口丢弃计数、生效豁免(如未认证 OS)。
- **deadman**:心跳证明"活着时会说话",deadman 证明"死了有人发现"。两主机互为看门人:各跑 uptime-kuma(push 型),对方 cron 每日 ping,走 Tailscale 零公网暴露;过渡期 healthchecks.io。§14 列的五类同机盲区全部由此覆盖。
- **磁盘盲区(F2)**:status-monitor 支持多探针路径;compose 增两条只读 bind ——`/etc/os-release → /host/fsprobe/rootfs`(statfs 任意文件即得该文件系统用量)、`/var/lib/docker/.runtime-fsprobe → /host/fsprobe/docker-data`(bootstrap 建空目录,零内容暴露)。**挂载属于 §5 权限矩阵的一部分,矩阵、policy 允许清单与 compose 同一提交更新**。片段见附录 D。
- MONITOR_EXCLUDE 排除 Runtime 自身 —— 心跳即其补偿控制,绑定评审。

**验收:** 演练:停 general-webhook,对侧 deadman 24h 内必告警;恢复后心跳含全部三类字段。

## 7. Phase 5 —— 供应链与部署治理(1–2 天,与 GHCR 迁移合并)

网络外置已撤回(见变更摘要);本 Phase 收敛为供应链。

**D4 —— general-webhook(公共仓库)二选一:**

| 路线 | 做法 | 代价 |
| --- | --- | --- |
| (a) 公共 CI → GHCR | 公共镜像匿名可拉,惠及其它使用方;Runtime 按 digest 钉;COMPATIBILITY 三方对账升四方(rev ↔ digest) | 公共仓库需维护 CI |
| (b) 治理化本地构建 | 构建走独立 `runtime-build.sh`(deploy 仍拒 `--build`);镜像打 `org.opencontainers.image.revision` label;doctor/live 断言运行容器 label == gitlink(附录 D) | 构建输入仍部分浮动 |

两条路共同前提:公共仓库 Dockerfile 基础镜像按 digest 钉(Go 依赖 go.sum 已覆盖)。

**Runtime 自有镜像(proxy / status-monitor / P6 adapter)**:CI 从仓库 Dockerfile 构建 → 私有 GHCR → digest 钉入 `.env`。§9"必须从仓库 Dockerfile 构建"的精神是版本归 Runtime 仓库所有,CI 构建同一 Dockerfile 并发布不违背,ADR 0002 明确此解释。

**部署面:**

- 生产 compose 去 `build:`;构建段移入 `docker-compose.build.yaml`,仅 CI/`runtime-build.sh` 显式 `-f` 叠加;
- policy 断言:compose JSON 无 `build` 键;`*_IMAGE` 匹配 `@sha256:` digest(过渡期 `local/` 前缀 WARN,设截止日转 FAIL);
- `bin/runtime-deploy.sh` 为唯一部署入口:doctor → 校验 `.doctor.stamp`(指纹一致且 < 15 min)→ `pull` → `up -d`;显式拒绝 `--build`;
- **配置出像(F6)**:若 ⑤ 证实 yaml 烘进镜像,改只读挂载 `local/general-webhook.yaml`,doctor 校验的与容器读的从此同一份;
- 可选:compose 内给 `runtime-egress` 配 ipam 固定子网,为 DOCKER-USER 仅放行出站 443 提供稳定锚点;
- 两份拓扑文档运维段改口:只教 deploy 脚本。

**验收:** policy 双断言生效;`runtime-deploy.sh --build` 拒绝退出;改 `.env` 不重跑 doctor 直接 deploy → stamp 不符拒绝;运行容器镜像 revision == gitlink(路线 b)或 digest == COMPATIBILITY 记录(路线 a)。

## 8. Phase 6 —— 日志面收编:profiles 热插拔(视 D1,1–3 天)

前置:P1(真解析)、P3(出口)、P5(镜像发布)。载体遵循 §9:**同一份 compose,两个 profile**,不另建编排。

1. **ADR 0002**:采纳 CONTAINER_LOG_CONTRACT.md 为唯一事件形状;记录 D1 逐主机决策;明确 §9"仓库 Dockerfile 构建"的 CI 解释;
2. **compose 新增** `runtime-log-fluent-bit`(profile: `log-fluent-bit`)与 `runtime-log-vector`(profile: `log-vector`);每主机 `.env` 设 `COMPOSE_PROFILES` 至多选一 —— **热插拔 = 一个受 doctor 看守的单变量**;
3. **doctor 门联动更新(同一提交)**:profiles 门从"必须为空"改为"∈ {∅, log-fluent-bit, log-vector} 且至多一个";§13.10 的服务数门改为"三核心 + 至多一个 adapter";sources 允许集加 `container-log`;新增 `LOG_WEBHOOK_TOKEN` 与 `LOG_ADAPTER_DATA_DIR`(owned-dir 检查复用现有模式,满足 §9.4/9.5 的独立状态目录与持久缓冲);
4. **输入路径按 D1 逐主机**(见 §9 决策矩阵):Vector 主机走 proxy `/logs`(§6 allowlist 扩项 + label 强制,负向测试同步),并成为该路径首个真实消费者;tokyo 走 unix forward 或记录豁免;
5. **§9.7 自排除**:push 模型天然满足(Runtime 服务保持 json-file,未配 fluentd driver 即不产出);proxy 模型靠 label/exclude;
6. adapter 加 healthcheck 并纳入心跳;live spec 的期望成员按 `COMPOSE_PROFILES` 推导(附录 B 注)。

**验收:** `COMPOSE_PROFILES=log-vector` → doctor 通过;设两个 profile → FAIL;live diff 把 adapter 当期望成员;出口 drop 常态 0;心跳含日志计数;tokyo 处置(切换或豁免)有 ADR 记录与对应 live 断言/豁免标记。

## 9. 决策点

**D1 —— 日志读取路径(逐主机,ADR 0002 记录):**

| 路径 | fluent-bit | Vector | 强制点 | 备注 |
| --- | --- | --- | --- | --- |
| proxy `/logs` + label 校验 | ✗ 无此输入 | ✓ `DOCKER_HOST=tcp://docker-api-proxy:2375` | proxy | Vector 主机推荐;须按 §6 纪律扩 allowlist 并配负向测试 |
| forward 推送(dockerd fluentd driver,**unix socket**) | ✓ `in_forward` 支持 `Unix_Path` | △ `fluent` source unix 支持待验 | dockerd | 唯一不触碰"无 HostPort"硬门(§1.4/§13.8)的推送形态;socket 目录挂载进 adapter,dockerd 以 unix:// 连;需实测 dual logging;opt-in 从 label 变为容器 logging 配置(显式性即特性) |
| 文件挂载(ADR 0001 现状) | ✓ | ✓ | 无 | 与 §5"宿主日志目录:禁止"及 §13.10 双重冲突;延续必须 ADR 级豁免同时修订两道门 —— 摩擦即特性 |

**禁止项:任何 adapter 挂 `/var/run/docker.sock`(§9.3)。**

出口白名单落地后读取路径的风险权重下降:契约统一在事件形状与出口,两主机可不同构。

**D3**:Debian 13 认证 = doctor 全绿 + 24h 心跳干净 → 加入允许集。
**D4**:见 P5。倾向 (a):公共项目 + 公共镜像是自然组合,且一并消除 F7 类"运行的是哪个构建"问题。

## 10. 未知项(需要材料)

| 项 | 用途 |
| --- | --- |
| `bin/runtime-compose-policy.py` | 对照 §13.8–10 盘点覆盖率,定 P2 静态分工 |
| ADR 0001 全文 | tokyo 现状授权边界与退出条件 |
| 公共 general-webhook 配置 schema | P1 断言路径、P3 通用能力设计 |
| Vector `fluent` source unix socket 支持 | D1 forward 分支可行性 |
| Phase 0 ①–⑥ 输出 | F1 / F6 / F7 定分支 |

## 依赖与时序

P0 → P1 → {P2, P3 并行} → P4(需 P2 输出)→ P5(D4,可与 P3 并行)→ P6(需 P1 + P3 + P5)。
核心约束:**出口白名单先于日志源认证;doctor 真解析先于任何新 source;adapter 镜像发布(P5)先于收编(P6)。**

## 附录 A —— sources 检查替换(P1)

```python
#!/usr/bin/env python3
# bin/check-webhook-config.py <config.yaml>
import sys, yaml

doc = yaml.safe_load(open(sys.argv[1], encoding="utf-8")) or {}

sources = doc.get("sources") or []          # 路径按公共仓库 schema 对齐
names = [s.get("name") for s in sources if isinstance(s, dict)]
allowed = {"container-resource", "container-status"}   # 允许集与版本联动(P4 加 heartbeat,P6 加 container-log)

if None in names or len(names) != len(set(names)) or set(names) != allowed:
    print(f"sources={names}", file=sys.stderr); sys.exit(1)

wh = doc.get("webhook") or {}               # 路径按公共仓库 schema 对齐
if wh.get("retain_payload") is not False:
    print("retain_payload 必须为布尔 false", file=sys.stderr); sys.exit(1)

ua = wh.get("url_allowlist") or []
if not ua or not all("api.telegram.org" in u for u in ua):
    print("url_allowlist 必须非空且仅 Telegram", file=sys.stderr); sys.exit(1)

# P3 联动:启用 container-log ⇒ allowlist 就绪
if "container-log" in names:
    lp = doc.get("log_policy") or {}
    if lp.get("mode") != "allowlist" or not lp.get("services"):
        print("container-log 已启用但 log_policy 未就绪", file=sys.stderr); sys.exit(1)

print("sources=" + ",".join(sorted(names)))
```

## 附录 B —— `topology.yaml`(P2 单一事实源)

```yaml
networks:
  monitor-internal:            # 宿主 Bootstrap 所有(§3.1)
    internal: true
    members: [runtime-general-webhook, runtime-docker-status-monitor]
  docker-observe:              # Runtime Compose 所有(§3.2)—— live 按名检查,不关心所有权
    internal: true
    members: [runtime-docker-api-proxy, runtime-docker-status-monitor]
  runtime-egress:
    internal: false
    members: [runtime-general-webhook]
socket_allowlist: [runtime-docker-api-proxy]
# P6:期望成员按 .env 的 COMPOSE_PROFILES 推导 ——
#   log-vector    → runtime-log-vector    加入 monitor-internal(+docker-observe,若走 proxy 路径)
#   log-fluent-bit→ runtime-log-fluent-bit 加入 monitor-internal
adapter_profiles:
  log-vector:    { service: runtime-log-vector }
  log-fluent-bit: { service: runtime-log-fluent-bit }
```

## 附录 C —— live 模式骨架(P2)

```bash
# 成员双向 diff(缺/多都报);探针容器按前缀排除
live_members() {
  docker network inspect "$1" \
    -f '{{range .Containers}}{{.Name}}{{"\n"}}{{end}}' 2>/dev/null \
    | grep -v '^runtime-probe-' | sort -u
}
spec_members() {
  python3 -c "import yaml
for m in yaml.safe_load(open('topology.yaml'))['networks']['$1']['members']:
    print(m)" | sort -u
}
for net in monitor-internal docker-observe runtime-egress; do
  got="$(docker network inspect -f '{{.Internal}}' "$net" 2>/dev/null)" \
    || { die "network missing: $net"; continue; }
  want="$(python3 -c "import yaml
print(str(yaml.safe_load(open('topology.yaml'))['networks']['$net']['internal']).lower())")"
  [[ "$got" == "$want" ]] || die "$net Internal=$got want=$want"
  miss="$(comm -23 <(spec_members "$net") <(live_members "$net") || true)"
  extra="$(comm -13 <(spec_members "$net") <(live_members "$net") || true)"
  [[ -z "$miss"  ]] || die "$net 缺少成员: $(echo $miss)"
  [[ -z "$extra" ]] || die "$net 多出成员: $(echo $extra)"
done

# docker.sock 持有者枚举(覆盖 §13.9 的 /run 旁路;pipefail 安全)
holders=""
while read -r c; do
  docker inspect "$c" -f '{{range .Mounts}}{{.Source}}{{"\n"}}{{end}}' \
    | grep -Eq '/(var/)?run/docker\.sock$' && holders="$holders $c"
done < <(docker ps --format '{{.Names}}')
extra="$(printf '%s\n' $holders | grep -vx 'runtime-docker-api-proxy' || true)"
[[ -z "$extra" ]] || die "docker.sock 越权持有:$extra"

# 出网探针:internal 平面必须 fail,egress 必须 pass
probe() {
  local name="runtime-probe-$RANDOM" got
  if docker run --rm --name "$name" --network "$1" \
       --entrypoint wget "$WEBHOOK_IMAGE" \
       -q --spider --timeout=4 https://api.telegram.org >/dev/null 2>&1
  then got=pass; else got=fail; fi
  [[ "$got" == "$2" ]] || die "egress probe $1: got=$got want=$2"
}
probe monitor-internal fail
probe docker-observe   fail
probe runtime-egress   pass   # 外网整体不可达会误报;报 FAIL 前可加参照目标区分

# inspect 投影断言(§6):不得含 Env/Cmd/Mounts;按 0.2 亦不得含 LogPath
proj="$(docker run --rm --network docker-observe --entrypoint wget "$STATUS_MONITOR_IMAGE" \
  -qO- http://docker-api-proxy:2375/containers/runtime-general-webhook/json 2>/dev/null || true)"
for f in '"Env"' '"Cmd"' '"Mounts"' '"LogPath"'; do
  if grep -q "$f" <<<"$proj"; then die "inspect 投影泄漏字段 $f"; fi
done
```

## 附录 D —— fsprobe、stamp 与镜像溯源片段

```yaml
# docker-status-monitor 追加(P4;§5 矩阵与 policy 允许清单同一提交更新)
- type: bind
  source: /etc/os-release                    # statfs 该文件 = rootfs 用量
  target: /host/fsprobe/rootfs
  read_only: true
- type: bind
  source: /var/lib/docker/.runtime-fsprobe   # bootstrap 创建的空目录
  target: /host/fsprobe/docker-data
  read_only: true
  bind: { create_host_path: false }
```

```bash
# doctor 末尾(P1);deploy 脚本核验(P5)
docker compose config --format json | sha256sum | awk '{print $1}' > .doctor.stamp
date +%s >> .doctor.stamp

# 镜像 ↔ gitlink 绑定(P5 路线 b;路线 a 改为 digest ↔ COMPATIBILITY 对账)
img_rev="$(docker inspect runtime-general-webhook \
  -f '{{index .Config.Labels "org.opencontainers.image.revision"}}')"
[[ "$img_rev" == "$expected_webhook_rev" ]] \
  || die "运行镜像 revision ($img_rev) ≠ gitlink ($expected_webhook_rev)"
```
