#!/bin/sh
# 容器启动入口：先等待数据库并执行 Prisma 迁移，再启动 Next.js standalone 服务。
# RUN_MIGRATIONS=false 可跳过迁移（例如数据库由独立的迁移任务管理）。
set -e

if [ "${RUN_MIGRATIONS:-true}" = "true" ]; then
  attempt=0
  until prisma migrate deploy --schema /app/prisma/schema.prisma; do
    attempt=$((attempt + 1))
    if [ "$attempt" -ge 30 ]; then
      echo "[entrypoint] 数据库迁移连续失败 30 次，放弃启动" >&2
      exit 1
    fi
    echo "[entrypoint] 数据库未就绪或迁移失败，3 秒后重试（$attempt/30）" >&2
    sleep 3
  done
  echo "[entrypoint] 数据库迁移完成"
fi

exec node server.js
