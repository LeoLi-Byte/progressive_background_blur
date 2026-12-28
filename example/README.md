# progressive_background_blur_example

`ProgressiveBlur` 的示例应用：在可滚动的彩色列表上放置底部模糊工具栏，并通过顶部滑杆实时调整 `sigmaEnd`。

## 运行

```bash
flutter pub get
flutter run
```

请选择已启用 Impeller 的设备；不支持着色器背景滤镜的后端会自动降级为普通子组件。
