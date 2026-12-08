# 5440 级数码后背的型号与尺寸

## SENSOR-01　按型号识别和选择传感器

Mac 和 iPad 的单张 LCC、全景及标定创建使用同一张型号表。每个型号都可单独选择，中文显示如「IQ180 5440（53.7 × 40.4 mm）」。5440 是画幅类别，括号中的长短边用于计算。能识别型号时，整幅、缩小输出或缺少焦平面像素密度的文件均采用该后背的物理尺寸。已裁切照片的裁切位置仍取决于源文件提供的几何信息。

型号表覆盖以下有规格资料的可更换摄影后背。表格按尺寸合并展示，软件按品牌、型号分别列出。

| 长边 × 短边（mm） | 型号 | 规格依据 |
| --- | --- | --- |
| 53.4 × 40.0 | Phase One IQ4 150MP、IQ4 150MP Achromatic、IQ4 100MP Trichromatic；Hasselblad H6D-100c、H6D-400c MS | [飞思 IQ4](https://www.phaseone.com/wp-content/uploads/2021/12/IQ_Camera_System_Overview_Flyer.pdf#page=1)、[H6D-100c](https://cdn.hasselblad.com/c4b07b28-b03e-437a-9de7-c8aa33ee3e99_h6d-100c-digital-back-en.pdf#page=2)、[H6D-400c MS](https://cdn.hasselblad.com/manuals/h6d/current/H6D_USER-GUIDE_EN.pdf#page=13) |
| 53.4 × 40.1 | Phase One IQ1 100MP、IQ3 100MP、IQ3 100MP Achromatic、IQ3 100MP Trichromatic | [飞思 2020 规格表](https://www.phaseone.com/wp-content/uploads/2024/01/Solution_Guide_2020_July.pdf#page=45)、[IQ1 与 IQ3 型号手册](https://g-foto.ru/zip/Phaseone_xf_iq1_100mp_RU.pdf#page=113)、[Trichromatic 规格表](https://www.profotshop.ch/shop/resources/downloads/IQ3_100MP_Trichromatic_Brochure.pdf#page=8) |
| 53.7 × 40.2 | Hasselblad H4D-60、H5D-60 | [哈苏 H4D](https://cdn.hasselblad.com/archive/2014/11/uk_us_h4d_range_user-manual_v16.pdf#page=133)、[哈苏 H5D](https://cdn.hasselblad.com/55c7dbe3-e935-4f44-a584-9589aa461fce_h5d-user-manual-en-v15-web.pdf#page=109) |
| 53.7 × 40.3 | Phase One IQ260 Achromatic；Mamiya Leaf Credo 80、Credo WS 80、Aptus-II 12、Aptus-II 12R、AFi-II 12、DM80 | [飞思 IQ2 手册](https://fccid.io/m/55c1a3563476bf865b0777b933ea5fb2c18def86b56b05f6d41101980ae912c3.pdf#page=95)、[Leaf Credo](https://captureintegration.com/download/MamiyaLeaf_Brochure_16pager_RGB_v1.18_2014.pdf#page=15)、[WS 版本](https://phaseone.co.kr/product/leaf-credo-80-ws-%EC%BB%AC%EB%9F%AC-%EC%A0%81%EC%99%B8%EC%84%A0-m/8576/category/64/display/1/)、[Leaf Aptus](https://ianbfoto.com/downloads/Brochures/MamiyaLeaf_Aptus_Brochure_912012.pdf#page=3)、[DHW 对 AFi 的机型表](https://www.photoscala.de/2013/07/11/kann-analog-und-digital-rolleiflex-hy6-mod-2/)、[DM80 套机所配后背](https://www.bhphotovideo.com/c/product/823189-REG/Mamiya_020_00980B_DM_Series_80Mp_DSLR_Camera.html/specs) |
| 53.7 × 40.4 | Phase One IQ180、IQ280、IQ3 80MP | [飞思 IQ1 手册](https://www.dtcommercialphoto.com/wp-content/upload/645DF-_IQ1_User_Guide_1.8.pdf#page=95)、[飞思 IQ2 手册](https://fccid.io/m/55c1a3563476bf865b0777b933ea5fb2c18def86b56b05f6d41101980ae912c3.pdf#page=95)、[飞思 IQ3 规格表](https://www.photo-digitaltransitions.com/wp-content/upload/IQ3-Tech-Specs.pdf#page=5) |
| 53.9 × 40.4 | Phase One P 65+、IQ160、IQ260、IQ3 60MP；Mamiya Leaf Credo 60、Credo WS 60 | [飞思后背资料](https://support.phaseone.com/knowledgebase/article/KA-01123/en-us)、[IQ3 规格表](https://www.photo-digitaltransitions.com/wp-content/upload/IQ3-Tech-Specs.pdf#page=5)、[Leaf Credo](https://captureintegration.com/download/MamiyaLeaf_Brochure_16pager_RGB_v1.18_2014.pdf#page=15)、[WS 发布说明](https://forum.luminous-landscape.com/index.php?topic=77755.0) |

飞思的镜头像圈汇总页把 IQ180、IQ280 和 60MP 后背一并列为 53.9 × 40.4 mm，各型号手册把 80MP 彩色 CCD 列为 53.7 × 40.4 mm。IQ3 100MP 的 2018 总表将短边写作 40 mm，2020 年逐型号表写作 40.1 mm。程序采用逐型号规格。型号表登记的是后背几何尺寸。各型号的 RAW 解码、黑白、多次曝光合成和 TIFF 校正能力需要各自的图像管线支持。型号缺失时仍可使用元数据或手动输入尺寸。

涉及 PhotonsPanorama 的 DigitalBack、PanoramaModel、LCCSensorFormat 与 LCCLensProfile，以及 Mac/iPad 的创建、单张校正、全景选择器和中英文本。SENSOR-01 可从 `git log -1 --grep='^SENSOR-01 '` 定位，无前置依赖。SENSOR-02 依赖该表解析旧配置，回退时应先回退 SENSOR-02。

### SENSOR-01 验证

- `PHOTONS_LANGUAGE=zh-Hans swift test -c release --filter 'LCCSensorFormatTests|PanoramaManualLCCTests|PanoramaPerspectiveTests'` 构建成功，16 项中 14 项通过，2 项因缺少指定的外部素材参数跳过。设置 `PHOTONS_HOLYOKE_DIR` 后单独运行 Holyoke 496–501，实际六张 3FR 的手动移轴回归通过。外部拼接 TIFF 那一项未提供。
- `xcodebuild -project Apps/iPad/PhotonsIPad.xcodeproj -scheme 'Photons iPad Preview' -configuration Debug -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/ipad -disableAutomaticPackageResolution CODE_SIGNING_ALLOWED=NO build` 通过。没有在 iPad 真机逐项点选。
- 用 Release 模块经 PanoramaSource 打开 P0007775.IIQ、全／半尺寸 Bayer DNG 和全／半尺寸 Capture One TIFF，5 个文件均自动返回 IQ4 150MP、53.4 × 40.0 mm。其余型号以规格表、每个条目的元数据用例和横竖画幅计算验证，缺少逐机 RAW 样片。
