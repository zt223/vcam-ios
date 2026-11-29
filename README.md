# 自研 VCam（我们自己的）

## 这是什么

在 **相机采样回调层** 替换画面的虚拟摄像头 dylib，对标 G9 / 四海的做法，
不依赖越狱，走全能签注入。

**v1（本版）**：本地视频注入 + 画面扰动
**v2（下一步）**：USB / TCP 实时收流（HJUD 协议，PC 端已经做好了）

## 为什么必须自己写

G9 的源码不在这台机器上（全盘搜过，没有任何 `.xm/.swift/.pbxproj/Makefile`）。
没有源码就没法往里加 USB 接收器，所以只能重写一个自己的。

## 代码结构

```
vcam.m                       单文件实现，不需要 Theos
  VCamPlayer                 播放本地视频 → 取 CVPixelBuffer
    perturb:                 放大 + 正弦漂移 + 亮度呼吸 + 颗粒
  VCamProxy                  包住抖音的 delegate，回调里换帧
  vcam_setSampleBufferDelegate   swizzle AVCaptureVideoDataOutput
.github/workflows/build.yml  GitHub Actions 编译（免费 macOS runner）
```

## 编译（不需要 Mac、不需要 Xcode）

1. 在 GitHub 建一个仓库，把 `vcam_self` 整个目录推上去
2. Actions 会自动跑 `build-vcam`
3. 跑完在 Artifacts 里下载 `vcam-dylib`，里面有 `vcam.dylib`

用的是 GitHub 的 macOS 14 runner，Xcode 自带 iPhoneOS SDK，
编译命令就是一句 `clang -arch arm64 -mios-version-min=15.0 -dynamiclib`。

## 安装

1. 抖音 IPA + `vcam.dylib`
2. 全能签 → 导入 IPA → **注入 dylib** 选 `vcam.dylib` → 签名 → 安装
3. 素材放到 App 的 Documents：

```
不会用文件 App？用 全能签 → 应用 → 抖音 → 文件，或者用爱思助手导入
路径：Documents/vcam/xxx.mp4
```

4. 想指定用哪个视频，在 `Documents/vcam/current.txt` 里写文件名
5. 打开抖音 → 拍视频/开直播 → 画面就是你的视频

## 日志（排障用）

```
Documents 或 tmp 下的 vcam.log
能看到：loaded / hooked / player / wrap
```

## 当前进度

- [x] 代码骨架（采样层替换 + 扰动 + 播放器）
- [x] GitHub Actions 编译流水线
- [ ] 真机验证（需要在你的 iPhone 18.3 上测）
- [ ] USB/TCP 接收（等 v1 跑通再加）

## 下一步会做什么

v1 跑通后，把 PC 端已经写好的 `usb_sender.py`（HJUD 协议）接进来：

```
PC ──USB──▶ usbmuxd ──▶ 手机 vcam.dylib 的 TCP 接收
                          → VTDecompressionSession 硬解
                          → 采样回调（带扰动）
```

协议文档：`D:\四海补丁\电脑端推流\USB协议-HJUD.md`
