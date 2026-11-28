# 參與拾光恢復

歡迎修正錯誤、校對翻譯、改善圖示和提供人工生成的測試案例。請先閱讀 SECURITY.md；不要在 Issue、PR、測試資料或截圖中放真實相片、磁碟身份及私人路徑。

恢復相關修改須使用唯讀來源；測試優先使用 `Tests/MakeFixtures.swift` 生成的媒體及 raw 映像。原始來源與結果的實體磁碟隔離、降權前不得寫出外接結果、暫停與接續、完整內容比對的保守隱藏規則，均須保持。

執行 `./build.sh` 及 `./Scripts/check.sh`。不需要為純文案或可逆的低影響樣式修改新增模仿實作的測試。

`Localizations/messages.json` 以 key 分組；語言代碼使用 script 標記，不能以國家或地區代替語言。前四個顯示名稱固定為繁體中文、繁體粵語中文、简体中文、简体粤语中文。簡體兩項可以覆寫自動轉換。新增譯文請註明母語或校對背景，不要宣稱未經確認的專業翻譯。

網站額外字串位於 `website/site-messages.json`，執行以下步驟同步靜態語言資料：

```sh
swiftc -swift-version 5 -parse-as-library Sources/Localization.swift Scripts/ExportWebLocales.swift -o build/ExportWebLocales
build/ExportWebLocales Localizations/messages.json website/site-messages.json website/dist/messages.json
```

視覺方向是南方廣東家庭、千禧年、復古 Windows 窗口。保留簡短標籤，將功能解釋放在 hover／鍵盤 focus 提示內。重要操作及錯誤不能改成難辨認的火星文。

程式與貢獻使用 GPL-2.0-or-later；請保留第三方授權。無須簽署額外 CLA。
