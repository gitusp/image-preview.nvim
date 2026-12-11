# image-preview.nvim

nvim の窓の中に画像を描くための nvim のプラグイン。[neovim-gui](https://github.com/gitusp/neovim-gui) の、画像の約束に従う GUI の上で動く。

- 画像のファイルを開くと、その画像を窓に描く。
- markdown の `![](...)` の画像は、[markdown-style.nvim](https://github.com/gitusp/markdown-style.nvim) が、このプラグインの API で、その行の下に描く。
- `http` と `https` の URL の画像は、`curl` で取ってから描く。
- 画像は、自然な大きさで描く。窓の文字の幅より広い画像は、その幅に縮めて描く。窓の文字の高さ − 1 行より高い画像は、その高さに縮めて描く。窓の大きさか、GUI のセルの大きさが変われば、描き直す。
- 描くのは GUI である。プラグインは、画像に要るセルを空けて、印を付ける。TUI と、約束に従わない GUI では、何もしない。

nvim 0.13 で動かす。URL の画像には、`curl` を使う。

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
- 開く画像のファイルの拡張子は、`png`、`jpg`、`jpeg`、`gif`、`heic`、`heif`、`webp`、`tif`、`tiff`、`avif` である。バッファは空の行 1 つで、画像はその下に描かれる。バッファは変えられず、`:w` で書くこともできない。GUI が読めなかったときは、その行に理由が出る。名前が `/` で始まらないバッファは扱わない。nvim の zip プラグインで開いた zip の中の画像は、zip プラグインが読む。
- markdown の画像を描くには、markdown-style.nvim も入れる。2 つのプラグインは、両方を新しい版にする。このプラグインだけを新しくすると、markdown の画像が見えなくなる。
- URL の画像は、`vim.fn.tempname()` の返すパスに保存する。このパスは、nvim のセッションの一時ディレクトリの中にある。nvim は、終了するときに、このディレクトリを消す。markdown-style.nvim と使うと、markdown のファイルを開いたときに、その中の URL に接続する。接続先は、markdown を書いた人が決める。同時に動く `curl` は 4 つまでで、ほかの URL は待つ。画像を持つバッファがすべて手放すと、その URL の取得は止まる。
- `curl` は、使う人の `.curlrc` を読まない。proxy は、`http_proxy` などの環境変数で渡す。
- 画像のファイルが変わったら、ほかのアプリから nvim に戻ったときか、`:e` で開き直したときに、描き直す。markdown の画像は、その画像の行を編集したときにも描き直す。
- どのタブページのどの窓にも出ていないバッファの画像は、GUI から手放す。そのバッファが窓に出たら、もう一度読む。読み直す間も、画像の行は同じ高さのままで、文字は動かない。
- 背の高い画像を窓の文字の高さより 1 行低くするのは、nvim が窓に文字の行を 1 行は残すからである。画像のファイルの行を窓の先頭にすると、画像の全体が見える。

画像の印のハイライトのグループは `NeovimGuiImage` である。GUI との約束のグループなので、変えない。

## ほかのプラグインから使う

ほかのプラグインは、このプラグインの API で、画像のセルを自分の `virt_lines` に置ける。`id`、load と unload、URL の取得は、このプラグインが扱う。

- `require("image_preview").api` が 1 のときだけ使う。nil なら、約束に従う GUI がないか、API のない古い版である。
- `hold(src, buf)` で、絶対パスか URL の画像をバッファに持たせる。
- `lines(img, width, height)` の行を、自分の extmark の `virt_lines` に置く。
- User autocmd `ImagePreviewChanged` で、`data.src` の画像を置き直す。
- `error(img)` で、GUI が画像を読めなかった理由を読む。
- `cell_size()` で、GUI のセルの幅と高さのポイント数を読む。画素の大きさを列と行に直すのに使う。
- セルを消してから、`release(img, buf)` で手放す。
- 関数を足しても、`api` は 1 のままである。`error` と `cell_size` のように後から足した関数は、あるかを確かめてから呼ぶ。

形と規則は、[design.md の API](docs/design.md#api) にある。

## テスト

nvim と python3 があれば、次のコマンドで全部のシナリオを動かせる。

```sh
python3 tests/run.py
```

シナリオの名前を渡すと、そのシナリオだけを動かす。`--show` を付けると、各手順の後の画面を表示する。テストは、GUI の代わりに、画像の load に返事をする偽の GUI を UI として attach する。API の使い手の代わりに、小さな使い手を読み込む。nvim は `--clean -n -i NONE` で起動し、終われば止める。URL の画像のテストは、`127.0.0.1` の HTTP のサーバーと `curl` を使う。`zip` のシナリオは、`zip` と `unzip` を使う。

## 文書

- [設計の草案](docs/design.md): 何を作るのか、GUI との約束、API、判断と測定。

## ライセンス

MIT。[LICENSE](LICENSE) を参照する。
