# syntax=docker/dockerfile:1

# Next.js 15 + Prisma 生产镜像：多阶段构建，最终镜像只含 standalone 产物。
# 构建：docker build -t nucas/jiaci:latest .
# 运行：见 docker-compose.yml（容器启动时自动执行 prisma migrate deploy）

FROM node:22-alpine AS base
# Prisma 在 Alpine 上需要 openssl；libc6-compat 兼容部分 Node 原生依赖
RUN apk add --no-cache libc6-compat openssl
WORKDIR /app

# ---------- 依赖 ----------
FROM base AS deps
COPY package.json package-lock.json ./
RUN npm ci

# ---------- 构建 ----------
FROM deps AS builder
COPY . .
# 以下变量会在 next build 时内联进产物，改值必须重新构建镜像
ARG SITE_URL=""
ARG NEXT_PUBLIC_UMAMI_SCRIPT=""
ARG NEXT_PUBLIC_UMAMI_WEBSITE_ID=""
# BUILD_WITHOUT_DB=1：构建机不连数据库，依赖库的页面跳过构建期预渲染（见 src/app/(public)/dict/page.tsx）
ENV SITE_URL=$SITE_URL \
    NEXT_PUBLIC_UMAMI_SCRIPT=$NEXT_PUBLIC_UMAMI_SCRIPT \
    NEXT_PUBLIC_UMAMI_WEBSITE_ID=$NEXT_PUBLIC_UMAMI_WEBSITE_ID \
    BUILD_WITHOUT_DB=1 \
    NEXT_TELEMETRY_DISABLED=1 \
    NEXT_PUBLIC_APP_VERSION=""
RUN npx prisma generate && npm run build

# ---------- 运行 ----------
FROM base AS runner
ENV NODE_ENV=production \
    NEXT_TELEMETRY_DISABLED=1 \
    PORT=3000 \
    HOSTNAME=0.0.0.0 \
    AUDIO_DIR=/data/audio

# 与 package.json 中的 prisma 版本保持一致：容器启动时用它在数据库上执行迁移
RUN npm install -g prisma@6.19.3

RUN addgroup -g 1001 -S nodejs \
 && adduser -S nextjs -u 1001 -G nodejs \
 && mkdir -p /data/audio \
 && chown -R nextjs:nodejs /data

COPY --from=builder --chown=nextjs:nodejs /app/.next/standalone ./
COPY --from=builder --chown=nextjs:nodejs /app/.next/static ./.next/static
COPY --from=builder --chown=nextjs:nodejs /app/public ./public
# 迁移文件与 schema：entrypoint 里执行 prisma migrate deploy
COPY --from=builder --chown=nextjs:nodejs /app/prisma ./prisma
# Prisma 查询引擎（Next 的 standalone 追踪可能漏掉，显式补上）
COPY --from=builder --chown=nextjs:nodejs /app/node_modules/.prisma ./node_modules/.prisma
COPY --chown=nextjs:nodejs docker/entrypoint.sh ./entrypoint.sh
RUN sed -i 's/\r$//' ./entrypoint.sh && chmod +x ./entrypoint.sh

USER nextjs
EXPOSE 3000

# 健康检查会真的探一次数据库与音频目录（见 src/app/api/health/route.ts）
HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --retries=3 \
  CMD wget -qO- http://127.0.0.1:3000/api/health > /dev/null || exit 1

ENTRYPOINT ["./entrypoint.sh"]
