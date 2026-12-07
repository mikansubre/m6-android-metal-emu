# Apple M6 Mac mini 向け 最小 Android Emulator（学マス動作検証・チューニング記録）

Android Studio を一切インストールせず、Apple M6 Mac mini（macOS 27.2 / 16 GB RAM）上で **最小限の Android Emulator + Vulkan (KosmicKrisp / MoltenVK)** を構築し、『学園アイドルマスター（学マス v3.6.0）』の疎通・ライブ完走・ボトルネック計測を行った検証プロジェクトです。

> **現在の到達点:** Android 16 (`android-36.1`) + Lv.1 チューニング構成で **学マス 3D ライブの完走に成功**（描画崩れなし）。

---

## 1. 検証環境

| 項目 | 実測値 |
| --- | --- |
| **ハードウェア** | Apple M6 (CPU 12コア: Super 2 + Performance 4 + Efficiency 6 / GPU 12コア Metal 4) |
| **メモリ / OS** | 16 GB Unified Memory / macOS 27.2 (16 KB ホストページ) |
| **ディスプレイ** | 5120 × 2880 (UI 2560 × 1440 @ 160 Hz) |
| **導入済み最小ツール** | Homebrew `openjdk@21`, `android-commandlinetools`, SDK `platform-tools` 37.0.3, `emulator` 37.3.10 |
| **システムイメージ** | `system-images;android-36.1;google_apis_playstore;arm64-v8a` (Android 16 / 4 KB ゲストページ) |
| **ディスク使用量** | SDK **3.6 GB** + AVD **11 GB**（学マス本体・フルアセット込み） / 残り空き **90 GiB** |

---

## 2. スクリプト一覧と使い方

| ファイル | 役割 |
| --- | --- |
| [`scripts/install-app.sh`](scripts/install-app.sh) | **`/Applications/GakuMas M6.app`** をビルド・アイコン生成・署名してインストール |
| [`scripts/setup-avd.sh`](scripts/setup-avd.sh) | `gakumas_m6` AVD の作成・設定更新（`--fhd` 1080×2424 推奨 / `--wqhd` 1440×3200）・App Nap 無効化 |
| [`scripts/run-metal.sh`](scripts/run-metal.sh) | CLI から Qt なしヘッドレス QEMU ＋ 自作 Swift/Metal UI (`GakuMasMetalUI`) を起動 |
| [`scripts/rotate.sh`](scripts/rotate.sh) | 別ターミナルからの手動回転 (`landscape` / `portrait` / `toggle`) |
| [`scripts/run-emu.sh`](scripts/run-emu.sh) | 標準 Qt 版エミュレータ起動（デフォルト MoltenVK / `--kosmickrisp` / `--headless` 対応） |
| [`scripts/switch-moltenvk.sh`](scripts/switch-moltenvk.sh) | Homebrew `molten-vk 1.4.2` (`--homebrew`) と同梱版 (`--bundled`) の安全切替 |
| [`scripts/debloat-guest.sh`](scripts/debloat-guest.sh) | 不要なプリインストール Google アプリ 27 個を無効化（Play ストア・GMS は維持、可逆） |
| [`scripts/verify-vulkan.sh`](scripts/verify-vulkan.sh) | ホスト/ゲストの Vulkan 情報・`vkjson`・Footprint・容量を一括診断 |
| [`metal-ui/`](metal-ui/) | 自作ネイティブ Swift + Metal + `libnghttp2` ゼロコピー MMAP クライアント（`build.sh` で 1 秒ビルド） |

### 基本コマンド

```bash
# 【おすすめ】/Applications/GakuMas M6.app をインストール（Finder / Spotlight から普通に起動可能）
./scripts/install-app.sh
open "/Applications/GakuMas M6.app"

# CLI から起動する場合
./scripts/run-metal.sh

# 解像度切替（データ保持：学マス内部レンダリングは固定なので --fhd 1080x2424 が省VRAMで最良）
./scripts/setup-avd.sh --fhd    # 1080x2424 @ 420dpi (デフォルト)
./scripts/setup-avd.sh --wqhd   # 1440x3200 @ 560dpi

# Homebrew MoltenVK 1.4.2 切替 / 復元
./scripts/switch-moltenvk.sh --homebrew
./scripts/switch-moltenvk.sh --bundled

# 起動後の診断（別ターミナル）
./scripts/verify-vulkan.sh
```

---

## 3. 疎通検証・A/B テストで判明した事実

| 構成 | 結果 | 特定できた原因 |
| --- | --- | --- |
| **Android 15 + KosmicKrisp (1.4.363)** | 起動・描画良好、ライブ途中でアプリ落ち (`SIGSEGV`) | ゲスト側旧 `vulkan.ranchu.so` (`on_vkUpdateDescriptorSets+848`) の NULL ポインタ参照バグ |
| **Android 16 (`36.1`) + `GuestUsesAngle`** | 著しい引っかかり (`Skipped 65 frames!`) | 裏プロセスごとに ANGLE が `VkDevice` を乱立し `IOAccelerator` が 346 MB → 969 MB に膨張 |
| **Android 16 (`36.1`) + KosmicKrisp (1.4.363)** | 新 Mesa 24.2 `gfxstream` (85 拡張) で右下灰色矩形などの描画崩れ → `VK_ERROR_DEVICE_LOST` で終了 | エミュ同梱 KosmicKrisp (`Mesa 26.3.0-devel`) の Metal 変換バグ＋遅延コマンド競合 |
| **Android 16 (`36.1`) + MoltenVK (デフォルト)** | **描画崩れなし**・約 4 分半稼働 → Safari 起動時の遅延直後にホスト `SIGSEGV` | `VulkanQueueSubmitWithCommands = on` の遅延実行 (`on_vkQueueFlushCommandsGOOGLE`) が破棄済み `VkBuffer=NULL` を `MVKBuffer::getMTLBuffer()` に渡す競合 |
| **Android 16 (`36.1`) + MoltenVK + Lv.1 チューニング** | **描画崩れなし・ライブ完走成功** | `VulkanQueueSubmitWithCommands = off` + `VulkanRobustness = on` + MoltenVK 並列シェーダーコンパイル + App Nap 無効化 + ゲスト 16 アプリ無効化 |

### 確認済みの重要設定ポイント
- **Emulator 37.3.10 の Vulkan ICD 切替変数**: `ANDROID_EMU_VK_ICD` だけではなく **`ANDROID_EMU_VK_SELECT_ICD`**（`moltenvk` / `kosmickrisp`）が必要。
- **ARM64 の音声デバイス**: `qemu-system-aarch64` (`virt`) では Intel HDA が非搭載のため `VirtioSndCard = on` が必須。ホスト遅延による `357ms` 書き込みブロックで `pcm_writei` I/O エラーハングが起きるため、App Nap 無効化・負荷削減が効く。
- **ネットワーク速度**: ホスト実測 **48.0 MB/s (384 Mbps)** に対し、QEMU SLIRP + `virtio-wifi` は **約 21.4 MB/s (171 Mbps)** で頭打ち（`-dns-server 1.1.1.1,8.8.8.8` で IPv6 フォールバック待ちは削減済み）。

---

## 4. 残っている課題（ライブ完走後の実測から）

1. **急な負荷スパイクへの弱さ・長時間時のメモリ膨張**
   - 起動直後は Footprint **2.2 GB**（`IOAccelerator` 190 MB）まで軽量化できたが、ライブ完走後の実測で **Footprint 11 GB**・ホストスワップ **4.47 GB** まで膨張。
   - 同時に MoltenVK 環境下で `External fence pool` が **4,561 個** まで単調増加するリークを観測。
2. **「最高画質」ロック**
   - ゲスト RAM を 8.4 GB まで増やしても Unity ログは `[Quality Level] Medium (1)` のまま。
   - 公式 `google_apis_playstore` (`user` / `dm-verity=enforcing`) は `ro.product.model = sdk_gphone64_arm64` / `GPU = Goldfish GFXStream (Apple M6)` が固定されているため、スマホ実機ホワイトリスト（例: Galaxy S24 Ultra / Adreno 750 等）に該当しない。

---

## 5. 次の最適化・発展ロードマップ

1. **短期的チューニング（既存構成のさらなる改善）**
   - Homebrew の最新 **`molten-vk 1.4.2`** への差し替え検証（同梱 1.1.323 の `External fence pool` リーク・Footprint 膨張の改善狙い）
   - ゲスト RAM を `6144 MB` に戻してデブロートと組み合わせ、16 GB ホストでのスワップ発生を抑制（負荷スパイク耐性向上）
   - 最新 upstream Mesa から **KosmicKrisp** 単体ビルドを検証（描画崩れ・`DEVICE_LOST` が修正されていれば、External fence リークがない KosmicKrisp の優位を活かせる）
2. **中期的発展（部分自作・超軽量化）**
   - `emulator -no-window`（ヘッドレス）＋ **超軽量 Swift / Metal 4 ネイティブ UI**（Qt ウィンドウ排除・160 Hz ディスプレイ最適化）
   - 必要に応じて `Virtualization.framework` / `libkrun` + `vmnet`（48 MB/s フル速度）＋ `virtio-gpu` Venus ベースへの移行を検討
