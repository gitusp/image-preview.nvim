# image-preview.nvim

nvim の窓の中に画像を描くための nvim のプラグイン。[neovim-gui](https://github.com/gitusp/neovim-gui) の、画像の約束に従う GUI の上で動く。

- 画像のファイルを開くと、その画像を窓に描く。
- markdown の `![](...)` の画像を、その行の下に描く。
- `http` と `https` の URL の画像は、`curl` で取ってから描く。
- 画像は、自然な大きさで描く。窓の文字の幅より広い画像は、その幅に縮めて描く。窓の文字の高さ − 1 行より高い画像は、その高さに縮めて描く。窓の大きさか、GUI のセルの大きさが変われば、描き直す。
- 描くのは GUI である。プラグインは、画像に要るセルを空けて、印を付ける。TUI と、約束に従わない GUI では、何もしない。

nvim 0.12 で動かす。markdown と markdown_inline の treesitter の parser を使う。どちらも nvim に入っている。URL の画像には、`curl` を使う。

## 使い方

init.lua で `setup` を呼ぶ。lazy.nvim なら、次のように書く。

```lua
{
	"gitusp/image-preview.nvim",
	main = "image_preview",
	opts = {},
}
```

lazy.nvim を使わなければ、リポジトリを 'runtimepath' に入れて、次を呼ぶ。

```lua
require("image_preview").setup()
```

- `setup` は、そのときに attach している UI から、約束に従う GUI があるかを確かめる。init.lua の中で呼べば、neovim-gui の属性を読める。読み込みを遅らせる設定は、まだ確かめていない。
- 約束に従う GUI がないか、nvim に `nvim__ns_set` がなければ、`setup` は何もしない。
- 開く画像のファイルの拡張子は、`png`、`jpg`、`jpeg`、`gif`、`heic`、`heif`、`webp`、`tif`、`tiff`、`avif` である。バッファは空の行 1 つで、画像はその下に描かれる。バッファは変えられず、`:w` で書くこともできない。GUI が読めなかったときは、その行に理由が出る。
- markdown の画像の相対パスは、markdown のファイルのディレクトリから読む。表のセルの中の画像、`![a][ref]` の形の画像、HTML の `<img>` は描かない。
- 'buftype' のある markdown のバッファの画像は描かない。LSP の hover の float が、これに当たる。
- URL の画像は、`stdpath("cache")` の下の `image-preview` に保存する。保存したファイルは消さない。markdown のファイルを開くと、その中の URL に接続する。接続先は、markdown を書いた人が決める。insert モードで打った URL は、insert モードを出たときに取る。同時に動く `curl` は 4 つまでで、ほかの URL は待つ。画像を持つバッファをすべて閉じると、その URL の取得は止まる。
- `curl` は、使う人の `.curlrc` を読まない。proxy は、`http_proxy` などの環境変数で渡す。
- 画像のファイルが変わったら、ほかのアプリから nvim に戻ったときか、その画像の行を編集したときか、`:e` で開き直したときに、描き直す。
- 背の高い画像を窓の文字の高さより 1 行低くするのは、nvim が窓に文字の行を 1 行は残すからである。画像の行か、その次の行を窓の先頭にすると、画像の全体が見える。2 つの行の両方が折り返すと、画像の 1 行が見えない。

画像の印のハイライトのグループは `NeovimGuiImage` である。GUI との約束のグループなので、変えない。

## テスト

nvim と python3 があれば、次のコマンドで全部のシナリオを動かせる。

```sh
python3 tests/run.py
```

シナリオの名前を渡すと、そのシナリオだけを動かす。`--show` を付けると、各手順の後の画面を表示する。テストは、GUI の代わりに、画像の load に返事をする偽の GUI を UI として attach する。nvim は `--clean -n -i NONE` で起動し、終われば止める。URL の画像のテストは、`127.0.0.1` の HTTP のサーバーと `curl` を使う。

## 文書

- [設計の草案](docs/design.md): 何を作るのか、GUI との約束、判断と測定。

## ライセンス

MIT。[LICENSE](LICENSE) を参照する。
