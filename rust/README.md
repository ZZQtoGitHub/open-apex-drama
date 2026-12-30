# ApexDrama Rust · Android ARM64 预览版

`rust` 分支从性能共存版 `1852bef6` 分出。首个 Rust 模块负责滚动、置顶和置底弹幕的轨道选择与拥挤时的丢弃策略。Flutter 仍负责排序、文字测量、时钟和绘制，播放沿用 media_kit。该分支不是全量重写，也不预设真机性能收益。

## 运行边界

- 渲染参数或数据变化时，Flutter 重新创建排轨器；每批最多 64 条，前 1–5 行保存各轨道上一条已接收的弹幕。批次之间复用同一块内存，不在每帧调用 FFI。
- Dart 分配并在 `finally` 中释放缓冲区。Rust 不保存指针、不接收文本或链接，只接收时间、文字宽度、画面宽度、显示模式和时长。版本化 C ABI 会校验行大小和批次范围。返回的轨道从 0 开始，-1 表示跳过。
- 默认构建使用 Dart 参考实现。Rust 预览版启用 `APEX_RUST=true`，不静默回退。`APEX_RUST_LIB` 仅用于主机测试，Android 使用随 APK 分发的 `libapex_core.so`。

## 验证与打包

在 Linux 仓库根目录安装 Rust 1.85.1、Flutter 3.47.9 并解析 Flutter 依赖后，可单独复核：

```sh
cargo test --manifest-path rust/Cargo.toml --locked
cargo build --manifest-path rust/Cargo.toml --locked --release
flutter test --concurrency=1 --dart-define=APEX_RUST=true \
  --dart-define=APEX_RUST_LIB="$PWD/rust/target/release/libapex_core.so" \
  test/danmaku_scheduler_test.dart test/danmaku_layer_test.dart
```

对照测试固定随机种子，覆盖 1–5 轨、固定/滚动、同一时间、不同宽度和跨批状态。边界用例另测恰好放行、满轨丢弃、生命周期和非法输入。

应用构建使用 fork 的 `Android Rust coexist ARM64` 工作流。CI 用 NDK r28c 交叉编译 ARM64 动态库，并同时打开 `apexCoexist`、`apexRust` 两个 Gradle 属性和 `APEX_COEXIST`、`APEX_RUST` 两个 Dart 定义。验包时同时检查原生导出和 Flutter AOT 对库名及符号的引用。

预览版包名 `com.apex.apexduanju.rust`，桌面名称「ApexDrama Rust」，禁用上游自动更新。仅使用临时测试签名，覆盖安装前请备份数据。不要创建 `v*.*.*` 标签。
