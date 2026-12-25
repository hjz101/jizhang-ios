# JiZhang 电脑大屏财务工作台 (`web-dashboard`)

零后端运维、纯浏览器运行的桌面级个人财务工作台。

## 两种无痛使用方式
1. **100% 本地离线模式**：从 iOS 端「设置 → 备份与恢复」导出 `.jizhangbackup`，直接拖入网页；使用浏览器内 WASM SQLite (`sql.js`) 直接打开，数据永不离开本机。支持批量修改分类并导出清洗后的 `ledger.sqlite`。
2. **云端 E2EE 实时同步模式**：直连你部署在 Cloudflare Workers 的 `sync-server`，通过 Web Crypto API (`HKDF-SHA256 + AES-256-GCM`) 在浏览器本地端到端解密。

## 本地启动与构建
```bash
cd web-dashboard
npm install
cp node_modules/sql.js/dist/sql-wasm.wasm public/sql-wasm.wasm
npm run dev     # 本地访问 http://localhost:5173
npm run build   # 构建静态站点 dist/，可直接部署到 Cloudflare Pages
```
