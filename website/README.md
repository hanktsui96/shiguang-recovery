# 拾光恢復官網

`dist/` 是可直接部署的靜態網站。使用同一個 AI 生成的廣東家屋背景及向量圖示，沒有真實恢復相片或掃描工作資料。

```sh
python3 -m http.server 4387 --directory website/dist
```

`release.json` 應指向實際已發行的 GitHub 安裝包、校驗碼及固定原始碼 commit。開發預設網址可指向發行頁；正式部署前核對連結。`site-messages.json` 配合根目錄 `Localizations/messages.json` 產生 `dist/messages.json`，見 CONTRIBUTING.md。

本機偏好只存 localStorage；複製審查提示只使用 clipboard。網站不讀取 raw 磁區、不要求上傳照片、不呼叫遠端 AI。下載到本機程式後才會使用 macOS 權限。

Site 託管身份與認證不隨公開原始碼分發。從這份來源另行部署時，建立自己的託管設定。
