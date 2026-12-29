# ARM64 性能共存测试包

此流程仅用于用户 fork 的性能分支，不是上游正式发版流程。

- 仓库：`ZZQtoGitHub/open-apex-drama`；分支：`perf/android-mobile`。
- 基于本地原有性能优化工作树提交；未自动合并 fork 主分支额外的提交。
- 仅由 GitHub Actions 编译，本地不安装工具链或编译 APK。
- 工作流：`.github/workflows/android-perf.yml`，推送上述分支后触发。
- 云端先执行 `flutter analyze`、全量测试与共存更新门禁测试。
- 仅编译 `android-arm64`，使用 release 优化模式和临时测试签名。
- 应用 ID：`com.apex.apexduanju.perf`；桌面名称：`ApexDrama 性能版`。
- 通过 `ORG_GRADLE_PROJECT_apexCoexist=true` 启用独立 ID，未设置时正式包配置不变。
- 构建带 `APEX_COEXIST=true`，禁用上游正式包的应用内更新，不启用 Mock 数据或性能探针。
- 上传前验证独立 ID、名称、仅 ARM64 原生库、Flutter/播放器原生库及 APK 签名。
- 产物为 Actions artifact，含 APK、`SHA256SUMS` 和带完整提交 SHA 的 `build-info.json`；保留 30 天。
- 不推送版本标签、不创建 Release、不合并或覆盖 `master`。

**安装说明：**可与正式版同时安装，数据目录互相隔离，不会自动带入正式版的观看记录与设置。
测试签名随 runner 变化；下一次测试包可能需先卸载旧性能版再安装，正式版不受影响。
云端构建及测试不能替代真机性能与播放回归验证，现有风险清单仍适用。
