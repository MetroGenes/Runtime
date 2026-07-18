# Runtime 主机更新

生产机只更新受 Git 管理的内容；`.env` 与 `local/` 不会被 `git pull` 覆盖。

## 标准更新顺序

```sh
cd /opt/runtime

# 1. Record revisions and back up webhook SQLite before changes
git rev-parse HEAD
git -C components/general-webhook rev-parse HEAD
cp -a "${WEBHOOK_DATA_DIR}/webhook.db" "${WEBHOOK_DATA_DIR}/webhook.db.bak.$(date +%Y%m%d%H%M%S)"

# 2. Fast-forward Runtime and sync submodule pins
git fetch --tags
git pull --ff-only
git submodule sync --recursive
git submodule update --init --recursive

# 3. Diff new keys from .env.example into the host .env manually
# 4. Validate and roll
./bin/runtime-doctor.sh
docker compose config -q
docker compose build --pull
docker compose up -d --wait
```

## 回滚

1. `git checkout <previous-runtime-commit>`
2. `git submodule update --init --recursive`
3. `docker compose build && docker compose up -d --wait`
4. 仅在不兼容的数据库迁移时恢复 SQLite 备份

## 禁止事项

- 在生产机直接修改受 Git 管理的 Dockerfile、Compose 或 submodule 指针
- 把真实 Token 写入 `local/general-webhook.yaml` 或任何会进入 build context 的文件
- 为 Runtime 发布宿主机端口或加入 `edge-nginx`
