# JiZhang Cloud Sync Relay (Cloudflare Workers + D1)

零月费个人/情侣双机实时同步中继，直接对接 App 内 `HTTPSyncAdapter`（免 Apple 开发者账号 / 免 iCloud）。

## 4 步免费部署

```bash
cd sync-server
npx wrangler login
npx wrangler d1 create jizhang-sync-db
# 把输出的 database_id 填入 wrangler.toml
npx wrangler d1 execute jizhang-sync-db --remote --file=schema.sql
npx wrangler secret put SYNC_AUTH_TOKEN   # 自定义一个长随机访问令牌
npx wrangler deploy
```

部署完成后会得到 `https://jizhang-sync-relay.<你的子域>.workers.dev`：
1. 在两台 iPhone 的 **我的 → 同步状态与冲突中心 → 云端同步与情侣共享** 中填入同一个服务地址、同一个访问令牌和同一个「同步空间邀请码」。
2. 点「测试连接」→「立即双向同步」即可完成换机同步或情侣实时记账同步。
3. 隐私保障：仅同步共享账本允许的实体（交易/拆单/账户/分类/预算/周期规则），工时、工资条、7天回访、冷静心愿单、攒钱罐、分期计划、小票照片均留在各自手机本地，绝不上传。
