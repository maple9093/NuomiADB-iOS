# 3D查看 (ModelViewer)

iPhone 3D 文件查看 App，液态玻璃风格，界面极简。

- 支持：GLB、GLTF、OBJ（可带同名 .mtl）、FBX、STL、PLY、DAE、USDZ/USD（原生 QuickLook）
- 不支持：BLEND（Blender 源文件，请导出 GLB 再打开）
- 查看器：打包进 App 的 three.js 0.170.0（MIT 许可，离线可用），拖动旋转、双指缩放
- iOS 16+，Bundle ID `com.aple.modelviewer`
- CI 编出未签名 IPA，需自签（全能签/SideStore 等）才能安装
