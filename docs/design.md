# 画像のプラグインの設計 (草案)

この文書は、nvim の窓に画像を描くプラグインの設計の草案である。プラグインは、このリポジトリ [gitusp/image-preview.nvim](https://github.com/gitusp/image-preview.nvim) に置く。

この文書は、そのリポジトリの docs の種である。後で、考え方、要件、仕様、判断、テストの文書に分ける。neovim-gui の docs と同じ分け方である。

この文書が「GUI の約束」と呼ぶものは、[neovim-gui](https://github.com/gitusp/neovim-gui) の `docs/spec.md` の「画像 (R10)」の節である。プラグインは、その節の版 1 に従う。その節の「置き場所」は、プラグインが守る規則である。置き場所の幅 C の選び方は、約束に入らない。このプラグインが決める ([置き場所](#置き場所))。

## 何を作るのか

neovim-gui で、画像を nvim の窓の中に見たい。neovim-gui の issue #125 の要望である。

- 画像のファイルを 1 つだけ開くと、その画像を窓に描く ([画像のファイルを開く](#画像のファイルを開く))。
- ほかのプラグインが画像のセルを自分の `virt_lines` に置けるように、[API](#api) を出す。markdown の `![](...)` の画像は、[markdown-style.nvim](https://github.com/gitusp/markdown-style.nvim) が、この API で置く ([D1](#d1-markdown-の画像はmarkdown-stylenvim-が見つけて置く))。
- URL の画像は、ファイルに保存してから描く ([URL の画像](#url-の画像))。
- 描くのは GUI である。画像に要るセルを `virt_lines` で空け、印を付けるのは、画像のファイルではこのプラグイン、API では使い手である。GUI は、窓も、スクロールも、markdown も知らない。
- 画像のファイルのバッファも、API の使い手も、同じ [置き場所](#置き場所) の式で C を選ぶ。違うのは、置く行と、画像を収めるセルの幅と高さである。この文書は、この幅と高さを枠と呼ぶ。

次のことはしない。

- 約束に従う GUI のない nvim で、何かをすること。TUI では、プラグインは何もしない。API も使えない。
- markdown の画像を見つけ、置くこと。markdown-style.nvim がする。
- 画像を、枠より広く置くこと。広い画像と背の高い画像は、置き場所の幅を減らし、縮めて描かせる。
- 画像の大きさを、使う人が変えられるようにすること。大きさは、画像の自然な大きさと、枠で決まる。
- SVG、PDF、数式、mermaid を、画像のファイルに変えること。

## GUI の約束のあらまし

正は neovim-gui の `docs/spec.md` である。ここでは、プラグインが使う部分だけを短く書く。

- GUI は、`nvim_set_client_info` の `attributes` に、`neovim_gui_image = "1"` と、セルの幅と高さのポイント数 `neovim_gui_cell_width` と `neovim_gui_cell_height` を入れる。値は `"7"` や `"7.5"` のような文字列である。
- 属性 `neovim_gui_image` を持つ UI の `chan` を、GUI のチャンネルと呼ぶ。
- プラグインは、GUI のチャンネルに、通知 `neovim_gui_image_load(id, path)` と `neovim_gui_image_unload(id)` を送る。`id` は 0 から 12543 の整数、`path` は絶対パスである。
- GUI は、読み終えたら、User autocmd `NeovimGuiImage` で返事をする。`data` は、読めたら `{id = id, width = width, height = height}`、読めなければ `{id = id, error = error}` である。`width` と `height` は、画像の自然な大きさのポイント数である。
- 返事の順は、load の順と同じとは限らない。
- GUI が持つ `id` と、読み込み中の `id` を、また load してはならない。unload の後は、同じ `id` をまた load できる。
- `id` の画像は、load の後は変わらない。ファイルが変わったら、新しい `id` で load し、返事の後にセルを置き直し、古い `id` を unload する。
- 印は、ハイライトのグループ `NeovimGuiImage` である。グループは、link でなく、自分の属性を 1 つ以上持つ。
- 印の付いたセルの文字列は、空白 1 つと、U+0300 から U+036F の結合文字 8 つである。2 つずつで、画像の `id`、置き場所の中の行 r、列 c、置き場所の幅 C を、112 進の 2 桁で表す。
- 置き場所の幅 C は、プラグインが選ぶ。高さ R は、C と、画像の自然な大きさと、セルの大きさから、約束の式で決める。
- 窓ごとに違う C を選ぶなら、`virt_lines` は、窓ごとに分けた namespace に置き、`nvim__ns_set` で 1 つの窓に限る。
- GUI のチャンネルの `ChanInfo` が起きたら、置き直す。
- GUI は、ネットワークに触れない。URL の画像は、プラグインがファイルに保存してから、そのパスを load する。

## 有効にする

使う人は、リポジトリを 'runtimepath' に入れ、init.lua で `require("image_preview").setup()` を呼ぶ。公開するのは、この `setup` と、ほかのプラグインのための [API](#api) である。

- GUI は、このプラグインを読み込まない。
- 2 回目からの `setup` は、何もしない。
- `setup` は、オプションを持たない。
- `setup` は、約束を確かめられたら、API の土台を作る。印のハイライトのグループと、GUI の返事、セルの大きさ、`FocusGained` の autocmd である。画像のファイルのバッファがなくても、API の使い手に要る。その後で、`api` を 1 にし、[画像のファイルを開く](#画像のファイルを開く) 部分を始める。

## 約束を確かめる

`setup` のときに、プラグインは GUI の約束を確かめる。次のどちらかなら、プラグインは何もしない。autocmd も、namespace も、ハイライトのグループも作らない。`api` は nil のままである。

- `vim.api.nvim__ns_set` がない。`nvim__ns_set` は、名前が `nvim__` で始まる、安定と約束されていない API である。これがなければ、窓ごとの置き場所を作れない。
- `nvim_list_uis()` の各 UI の `chan` を `nvim_get_chan_info` に渡し、`client.attributes` を読む。`neovim_gui_image` が `"1"` で、`neovim_gui_cell_width` と `neovim_gui_cell_height` が正の数の UI がない。

確かめ方は、次のとおりである。

- 値が `"1"` でない UI は、約束を使わない。プラグインの知らない版だからである。
- セルの大きさの文字列は、`tonumber` で読む。読めない値と 0 以下の値は、属性がないのと同じに扱う。GUI は、`"7"` や `"7.5"` を送る ([D12](#d12-使い手も-gui-も作らない状態は扱わない))。
- 条件に合う UI があれば、最初に見つけた UI の `chan` を GUI のチャンネルとし、その属性のセルの大きさを使う。`api` を 1 にする。
- 確かめるのは、`setup` のときの 1 回だけである。後から attach した UI と、外れた UI は見ない。
- nvim は、`--embed` のとき、`nvim_ui_attach` を受け取ってから init.lua を読む。neovim-gui は、attach の前に `nvim_set_client_info` を送る。そのため、init.lua の中の `setup` は属性を読める。根拠は neovim-gui の D51 にある。

## 画像のファイルを開く

`setup` は、次のパターンの `BufReadCmd` を作る ([D2](#d2-画像のファイルは空の行-1-つの下に描く))。

```
/*.png,/*.jpg,/*.jpeg,/*.gif,/*.heic,/*.heif,/*.webp,/*.tif,/*.tiff,/*.avif
```

- 形式は、neovim-gui の D59 で、ImageIO が読めると確かめたものである。拡張子の大文字と小文字は、'fileignorecase' に従う。macOS の nvim では、既定で区別しない。
- パターンが `/` で始まるので、名前が絶対パスのバッファだけを扱う。`hold` は、ほかのパスを受け取らないからである ([D11](#d11-画像のファイルのバッファは公開の-api-だけで置く))。
- zip.vim は、zip の中のファイルを、`zipfile:///x.zip::a.png` のような名前で開く。パターンが `*.png` なら、この名前でも `BufReadCmd` が起きる。`/*.png` なら起きず、zip.vim だけが読む。nvim 0.12.7 で、2026-12-07 に、1 回ずつ確かめた。
- 画像のファイルのバッファは、公開の [API](#api) だけで画像を置く。API のほかの使い手と同じく、`hold`、`lines`、`error`、`release` を呼び、`ImagePreviewChanged` で置き直す ([D11](#d11-画像のファイルのバッファは公開の-api-だけで置く))。
- `BufReadCmd` は、ファイルを読まない。バッファを、空の行 1 つにする。
- バッファの 'buftype' を `nowrite`、'swapfile' を off、'undolevels' を -1、'modifiable' を off にする。'modified' は off に戻す。
- 'buftype' が `nowrite` なので、`:w` は E382 で失敗する。空の行を、画像のファイルに書くことはない。
- 'filetype' は設定しない。
- バッファは、そのファイルの画像を持つ。パスは、バッファの名前を `vim.fs.normalize` で正規化したものである。
- 画像は、行 0 の下に置く。各窓のビューに、行 0 の 0 列の extmark を 1 つ置く ([置き場所](#置き場所))。
- 返事の前と、GUI が読めなかったときは、セルを置かない。
- ファイルがなければ、空のバッファのまま、何も置かない。
- GUI が読めなければ、行 0 に、返事の `error` を書く。改行は空白にする。後で読めたら、行 0 を空に戻す。API の使い手のバッファには、`error` を書かない。使い手は、[API](#api) の `error` で読む。
- 行 0 は、`nvim_buf_set_text` で書き換える。行 0 の extmark は、行 0 に残る。1 行のバッファの行 0 を `nvim_buf_set_lines` で書き換えると、(0, 0) の extmark は、バッファにない行 1 に動いた。nvim 0.12.7 で、2026-12-07 に、1 回ずつ確かめた。
- `error` は、画像が覚える。API で持った画像のファイルを GUI が読めなかった後に、そのファイルを開くと、load し直さず、行 0 に、覚えた `error` を書く。
- `:e` で開き直すと、nvim は `BufUnload` の後に `BufReadCmd` を起こす。プラグインは、`BufUnload` で画像を手放し、`BufReadCmd` で新しい `id` で読み直す。nvim 0.12.7 で、この順を確かめた。1 回である。

## API

ほかのプラグインは、この API で画像を持ち、そのセルを自分の `virt_lines` に置く。markdown-style.nvim は、markdown の画像をこの API で置く ([D1](#d1-markdown-の画像はmarkdown-stylenvim-が見つけて置く))。

持つものは、次のように分ける。

- このプラグインは、約束の確認、`id`、load と unload、返事、ファイルの変更の確認、URL の取得とキャッシュ、R の式、セルの文字列を持つ。
- 使い手は、画像を見つけること、`src` を決めること、枠、置く行、extmark を持つ。いつ画像を持ち、いつ手放すかも、使い手が決める。
- 使い手は、GUI の約束を直接扱わない。`id` を配らず、load と unload も送らない。

```lua
local ip = require("image_preview")
if ip.api == 1 then
	local img = ip.hold(src, buf)
	local lines = ip.lines(img, width, height)
	local keep = ip.loaded(img)
	local why = ip.error and ip.error(img)
	local cell_width, cell_height = ip.cell_size and ip.cell_size()
	ip.release(img, buf)
end
```

| 名前 | 動作 |
|---|---|
| `api` | API の版である。`setup` が約束を確かめられたら 1 で、そうでなければ nil である |
| `hold(src, buf)` | バッファ `buf` に、`src` の画像を持たせ、その画像を返す。新しい画像は、load か URL の取得を始める |
| `release(img, buf)` | `buf` が画像を手放す。持つバッファがなくなれば、取得を止め、GUI に unload させる |
| `loaded(img)` | GUI が画像を持つか、読み込み中なら真である |
| `lines(img, width, height)` | `width` 列、`height` 行の枠に収まる、最も広い置き場所の `virt_lines` である。`#lines` は R である。GUI が画像を持たないときと、`width` が 1 より小さいときは nil である |
| `error(img)` | GUI が、最後の load の返事で、画像を読めなかった理由である。返事の `error` の文字列で、改行もそのまま返す。最初の返事の前と、読めた返事の後は nil である。`api` が 1 になった後に足した関数である |
| `cell_size()` | GUI のセルの幅と高さのポイント数である。GUI が最後に知らせた値を返す。`api` が 1 になった後に足した関数である |
| User autocmd `ImagePreviewChanged` | 画像のセルが変わったときに起きる。`data.src` は、`hold` に渡した `src` である |

`api` は、次のように読む。

- 使い手は、`api` が 1 のときだけ、ほかの関数を呼ぶ。
- 関数を足しても、`api` は 1 のままである。後から足した関数は、使い手が、あるかを確かめてから呼ぶ。今は、`error` と `cell_size` がこれに当たる ([D9](#d9-api-に関数を足してもapi-は-1-のままにする))。
- `api` を変えるのは、今ある関数の意味が変わるときだけである。
- `api` のない古い版でも、`api` は nil と読める。古い版は、markdown の画像を自分で置く。markdown-style.nvim は、`api` が 1 のときだけ画像を置く。そのため、2 つのプラグインのどの版を組み合わせても、markdown の画像を置くのは、多くても片方である。
- 出す順は、markdown-style.nvim の [#72](https://github.com/gitusp/markdown-style.nvim/issues/72) が先で、このリポジトリの [#6](https://github.com/gitusp/image-preview.nvim/issues/6) が後である。新しいこのプラグインと古い markdown-style.nvim の組では、markdown の画像が見えなくなる。使う人は、両方を更新する。

`hold` は、次のように画像を持つ。

- `src` は、絶対パスか、`http` か `https` の URL である。スキームの大文字と小文字は区別しない。ほかの `src` では、`hold` は error を投げ、load も取得もしない。
- markdown の `link_destination` を、絶対パスか URL に読むのは、使い手である。相対パスの起点と escape は、文書の形式の規則だからである。
- このプラグインは、`src` を正規化しない。同じファイルでも、`src` の文字列が違えば、別の画像である。画像のファイルのバッファは、`vim.fs.normalize` で正規化したパスで持つ。同じ画像を共に持つには、使い手も `vim.fs.normalize` で `.` と `..` を解く。
- ファイルでないパスも持つ。load はしない。ファイルになった後、印を確かめるときに load する ([id と unload](#id-と-unload))。
- 持つのは、バッファごとである。同じバッファで同じ `src` を 2 回 `hold` しても、持つのは 1 回で、1 回の `release` で手放す。
- `hold` は、モードを見ない。新しい URL の画像は、いつもすぐに取得を始める。いつ `hold` するかは、使い手が決める。

insert モードの間に打った URL を取らない規則は、使い手に移した。

- 前は、このプラグインが、insert モードと Replace モードの間に見つけた URL を、`InsertLeave` まで取らなかった。`()` を先に打つ書き方では、URL を 1 文字打つたびに、別の URL の画像ができるからである。
- 今は、markdown-style.nvim が、insert モードか Replace モードの間に読んだ URL を、normal モードに戻ったときの `ModeChanged` で `hold` する。`<C-o>` と `<C-r>` で動かすコマンドの間は、待ったままである。
- `InsertLeave` は使わない。`<C-c>` で insert モードを出ると、`ModeChanged` は起きるが、`InsertLeave` は起きないからである。2026-12-07 に、1 回ずつ確かめた。`ModeChanged` では、`<C-c>` の後に URL を 1 回要求した。`InsertLeave` では、一度も要求しなかった。

`release` と `loaded` は、次のように使う。

- 使い手は、画像のセルを消してから、`release` を呼ぶ。unload した `id` のセルを、`flush` に出さないためである。
- このプラグインは、使い手のバッファを unload しても、その画像を手放さない ([D8](#d8-api-の画像は持つ使い手が手放す))。`BufUnload` で手放すのは、画像のファイルのバッファの画像だけである。
- markdown-style.nvim は、バッファをやめるときに、すべての画像を手放す。バッファの unload、wipe、filetype の変更が、これに当たる。
- `loaded` は、URL の取得の間と、取得に失敗した後と、GUI が読めなかった後は偽である。
- 使い手は、`loaded` で [D3](#d3-id-は順に配り画像はバッファを閉じるまで持つ) の時機を守る。`loaded` が真の画像は、文字が参照しなくなっても、バッファをやめるまで持つ。偽の画像は、すぐに手放してよい。

`lines` は、次の行を返す。

- C と R は、[置き場所](#置き場所) の式で、枠から選ぶ。1 列でも枠より高い画像は、1 列で置く。
- 各行は、1 つの chunk である。hl は `NeovimGuiImage` である。
- 使い手は、返った行を、自分の extmark の `virt_lines` に置く。窓ごとに違う枠を渡すなら、約束のとおり、窓ごとの namespace に置き、`nvim__ns_set` で 1 つの窓に限る。
- markdown-style.nvim の枠は、markdown-style.nvim の design.md の [画像](https://github.com/gitusp/markdown-style.nvim/blob/main/docs/design.md#画像) の節にある。

`ImagePreviewChanged` は、次のときに起きる ([D7](#d7-セルが変わったことはuser-autocmd-で古い-id-の-unload-の前に知らせる))。

- プラグインが待つ返事が届いた。GUI が読めたときも、読めなかったときも起きる。
- GUI のセルの大きさが変わった。GUI が持つ画像ごとに起きる。`cell_size` は、そのときにはもう新しい大きさを返す。
- 画像のファイルがなくなり、セルが消える。

次のように扱う。

- URL の取得に失敗したときは、起きない。load を送らないので、セルは変わらない。
- プラグインは、返事、ファイルの変更、セルの大きさの変更を扱う中で、autocmd を起こす。古い `id` を unload するのは、その後である。
- 使い手は、autocmd が返る前に、`data.src` の画像のセルを置き直す。そうすれば、unload した `id` のセルは、どの `flush` にも出ない。
- どのバッファが持つ画像でも起きる。画像のファイルのバッファだけが持つ画像でも起きる。

## markdown の画像を見つける

この節の規則は、markdown-style.nvim の design.md の [画像](https://github.com/gitusp/markdown-style.nvim/blob/main/docs/design.md#画像) の節に移した ([D1](#d1-markdown-の画像はmarkdown-stylenvim-が見つけて置く))。markdown-style.nvim は、`![](...)` を見つけ、`link_destination` を絶対パスか URL に読み、[API](#api) で画像を持つ。

## 置き場所

R の式と、置き場所の行の作り方は、GUI の約束の「置き場所」のとおりである。C の選び方は、約束に入らない。このプラグインは、枠に収まる最も広い C を、次の式で選ぶ ([D5](#d5-背の高い画像は置き場所の幅を減らして窓に収める))。

```
fit = max(1, floor(枠の高さ × cell_height × width / (height × cell_width)))
C = min(ceil(width / cell_width), 枠の幅, fit)
drawn = min(C × cell_width, width)
R = ceil(drawn × height / width / cell_height)
```

- `width` と `height` は返事の値、`cell_width` と `cell_height` は GUI のチャンネルの属性の値である。単位はポイントである。
- 式は、この順に、Lua の数で計算する。誤差で 1 つ大きくなった C と R の分は、GUI が背景だけを描く。
- 枠の幅が 1 より小さければ、置かない。
- fit は、R が枠の高さを超えない、最も広い C である。1 より小さくはしない。1 列でも枠より高い画像は、1 列で置く。
- R は、12544 を超えない。セルの文字列は、行 r を 12543 までしか表せないからである。
- 置き場所の各行は、`virt_lines` の 1 行で、1 つの chunk である。chunk の文字列は、c が 0 から C − 1 のセルの文字列をつなげたものである。hl は `NeovimGuiImage` である。
- セルの文字列は、約束の Lua と同じものを作る。結合文字の UTF-8 は、先に 112 個作っておく。

枠を決めるのは、置く側である。

- 画像のファイルのバッファの枠は、窓の文字の幅と、窓の文字の高さ − 1 行である。nvim は、窓に文字の行を 1 行は残すからである。根拠は [D5](#d5-背の高い画像は置き場所の幅を減らして窓に収める) にある。
- 窓の文字の幅は、`getwininfo()` の `width - textoff` である。0 以下なら、その窓には置かない。
- 窓の文字の高さは、`getwininfo()` の `height` である。'winbar' の行を含まない。
- 画像のファイルのバッファの行 0 は空で、折り返さない。行 0 を窓の先頭にすると、置き場所の全体が見える。
- API の使い手は、`lines` の `width` と `height` で枠を渡す。画像の行が折り返すときに全体を見せる枠の高さは、[D5](#d5-背の高い画像は置き場所の幅を減らして窓に収める) の測定から決まる。markdown-style.nvim の枠は、markdown-style.nvim が決める。

画像のファイルのバッファでは、窓ごとに namespace を分ける。

- 窓 `win` の namespace は、`image_preview.win<win>` である。作ったときに、`nvim__ns_set(ns, {wins = {win}})` で、その窓に限る。この namespace と、置いた extmark の組を、窓のビューと呼ぶ。
- ビューは、窓が画像のファイルのバッファを出す間だけある。窓が別のバッファを出したとき、窓を閉じたとき、バッファを unload したときに、extmark を消して、ビューを捨てる。
- ビューの extmark は 1 つで、extmark の id は 1 である。置き直すときは、`lines` が返れば、その extmark に置く。nil なら、extmark を消す。
- `virt_lines_overflow` と `virt_lines_leftcol` は、既定のままにする。

## 置き直す時機

この表は、画像のファイルのバッファの画像を置き直す時機である。画像のファイルのバッファは、API の使い手として、`ImagePreviewChanged` で置き直す。ほかの API の使い手の画像は、その使い手が置き直す。

| 変わったもの | 時機 | 置き直すもの |
|---|---|---|
| 返事 | User autocmd `NeovimGuiImage` | その画像。`ImagePreviewChanged` を起こす |
| セルの大きさ | GUI のチャンネルの `ChanInfo` | GUI が持つすべての画像。画像ごとに `ImagePreviewChanged` を起こす |
| 画像のセル | User autocmd `ImagePreviewChanged` | 名前を正規化したパスが `data.src` の、画像のファイルのバッファを出すすべての窓。行 0 も書き直す |
| 窓の文字の幅と高さ | `WinResized`、`VimResized`、`OptionSet` | 幅か高さが、置いたときと違う窓 |
| イベントのない窓の大きさ | decoration provider の `on_end` | 今のタブページの窓のうち、幅か高さが置いたときと違う窓 |
| 窓が出すバッファ | `WinNew`、`BufWinEnter` | その窓 |
| 画像のファイル | `FocusGained`、`hold`、`BufReadCmd` | ファイルが変わった画像。返事のときか、ファイルがなくなったときに置き直す |
| API の使い手の画像のセル | User autocmd `ImagePreviewChanged` | 使い手が、`data.src` の画像のセルを置き直す |

- `ChanInfo` では、`v:event.info.id` が GUI のチャンネルのときだけ置き直す。セルの大きさは、`v:event.info.client.attributes` から読み直す。読めなければ、前の値のまま置き直さない。
- `OptionSet` は、'number'、'relativenumber'、'numberwidth'、'signcolumn'、'foldcolumn'、'statuscolumn' である。どれも `textoff` を変える。local の値でも、すべての窓を見る。幅も高さも変わらない窓は、置き直さない。
- 'signcolumn' が `auto` で sign が現れたときのように、イベントなしで幅が変わることがある。`on_end` は、`flush` の前に新しい幅を見る。ここで置いた extmark は、その `flush` で描かれる。markdown-style.nvim と同じ方法である。
- 'winbar' を足すと、窓の文字の高さが 1 行減る。nvim 0.12.7 は、このとき `WinResized` を起こさなかった。'cmdheight' では起こした。2026-12-06 に、1 回ずつ確かめた。'winbar' の高さも、`on_end` が見る。
- イベントで置ける時機は、`on_end` を待たない。`on_end` だけで置いても、どの `flush` の画面も同じだったが、GUI に送る byte が増えた ([D12](#d12-使い手も-gui-も作らない状態は扱わない))。
- 窓の大きさと、使い手のバッファの中身が変わっても、`ImagePreviewChanged` は起きない。使い手が自分で見る。

## id と unload

プラグインは、画像を、パスか URL ごとに 1 つ持つ ([D3](#d3-id-は順に配り画像はバッファを閉じるまで持つ))。同じ画像を、いくつのバッファといくつの窓が使っても、GUI に読ませるのは 1 回である。

`id` は、次のように配る。

- 0 から順に配る。12543 の次は 0 に戻る。
- 今 GUI が持つ `id` と、読み込み中の `id` は、飛ばす。すべての `id` が使われていれば、error を投げる。使い切るには、少なくとも 6272 個の画像を同時に持つことになる ([D12](#d12-使い手も-gui-も作らない状態は扱わない))。
- unload した `id` は、ほかの 12543 個の `id` を配るまで、また配らない。GUI は、unload を受け取る前に読み終えていれば、返事をする。その返事が unload の後に届いても、新しい画像の返事と取り違えない。
- 返事の `id` が、プラグインの待つ `id` でなければ、返事を無視する。

画像を持つのは、バッファである。

- 画像のファイルのバッファは、そのファイルの画像を持つ。`BufUnload` で、そのバッファの窓の extmark を消してから、画像を手放す。
- API の使い手は、`hold(src, buf)` でバッファ `buf` に画像を持たせ、`release(img, buf)` で手放す。いつ手放すかは、使い手が決める ([API](#api))。
- 画像のファイルのバッファと、使い手のバッファが、1 つの画像を共に持つことがある。
- 持つバッファがなくなった画像を unload する。読み込み中の `id` も unload する。GUI は、読み込み中の `id` の unload では、読み終えた画像を捨て、返事をしない。

ファイルが変わったら、新しい `id` で読み直す。

- 画像のファイルの印は、`vim.uv.fs_stat` の mtime の秒とナノ秒と、大きさである。ファイルがなければ、印はない。
- 印を確かめるのは、その画像を `hold` したとき、`FocusGained` のとき、画像のファイルの `BufReadCmd` のときである。`FocusGained` では、プラグインが持つすべての画像を確かめる。
- 印が変わったら、新しい `id` で load する。返事が届くまで、セルは古い `id` のままである。返事が届いたら、セルを新しい `id` と大きさで置き直し、`ImagePreviewChanged` を起こし、それから古い `id` を unload する。
- 新しい `id` を読めなかったら、セルを消し、`ImagePreviewChanged` を起こしてから、古い `id` を unload する。
- 返事を待つ間に、また印が変わったら、待っている `id` を unload し、もう一度新しい `id` で load する。
- ファイルがなくなったら、セルを消し、`ImagePreviewChanged` を起こしてから unload する。また現れたら、load する。

## URL の画像

URL の画像は、プラグインが `curl` で取り、ファイルに保存してから、そのパスを load する ([D4](#d4-url-の画像はcurl-でキャッシュのディレクトリに保存する))。GUI は、ネットワークに触れない (neovim-gui の D59)。

- 扱うのは、`http` と `https` の URL だけである。
- 保存先は、`stdpath("cache") .. "/image-preview/"` の下の、URL の SHA-256 の 16 進の名前のファイルである。拡張子は付けない。
- `vim.system` で、次の引数の `curl` を動かす。シェルは通さない。

```
curl --disable --globoff --silent --show-error --fail --location --max-redirs 5
     --proto =http,https --proto-redir =http,https
     --connect-timeout 10 --max-time 60 --max-filesize 67108864
     --output <一時ファイル> --url <URL>
```

- `--disable` で、使う人の `.curlrc` を読まない。`.curlrc` に宛先を限らないヘッダーがあれば、ほかの人が決めた接続先にも届くからである。markdown の画像では、接続先を決めるのは markdown を書いた人である。`--disable` は、最初の引数のときだけ効く。proxy は、`http_proxy` などの環境変数で渡せる。`--disable` でも、`http_proxy` の proxy に接続することを、curl 8.7.1 で確かめた。2026-12-07 に、1 回である。
- `--globoff` で、URL の `[]` と `{}` を広げない。広げると、1 つの画像の URL が、`[1-99999]` で 99999 回の取得になる。
- `--url` で渡すので、`-` で始まる URL も、オプションとして読まれない。
- `--proto` と `--proto-redir` で、`file:` などへの redirect を断る。
- 一時ファイルは、保存先の名前に、nvim の pid と、nvim の中で数えた番号を付けた名前である。`curl` が終わったら、`os.rename` で保存先に移す。GUI に、書き途中のファイルを読ませないためである。2 つの nvim が同じ URL を取っても、互いの一時ファイルを壊さない。
- 終わったことは、`vim.system` のコールバックで知る。コールバックは nvim の API を呼べないので、`vim.schedule` で、main loop に戻ってから扱う。
- 同時に動く `curl` は、4 つまでである。ほかの URL は、`hold` された順に列で待つ。`curl` が 1 つ終わるたびに、列の先頭の URL を取り始める。
- 取っている途中の URL と、列で待つ URL は、もう一度は取らない。
- `vim.system` は、SIGTERM で止まった `curl` を、`code` が 0、`signal` が 15 と知らせる。nvim 0.12.7 で、2026-12-07 に確かめた。そのため、`code` と `signal` の両方が 0 のときだけ、取れたとする。プラグインが止めた `curl` は、その前に取得の一覧から外すので、ここには来ない。ほかのプロセスが止めた `curl` が来る ([D12](#d12-使い手も-gui-も作らない状態は扱わない))。
- 同じ nvim の中では、1 つの URL を 1 回だけ取る。取れたら、その URL を覚える。画像を持つバッファがなくなった後に、また `hold` されたら、保存したファイルをそのまま load する。
- 取れなかったら、load しない。`ImagePreviewChanged` も起こさない。取れなかったことは、覚えない。画像を持つバッファがなくなった後に、また `hold` されたら、もう一度取る。
- 取り終える前に、画像を持つバッファがなくなったら、その URL の取得を止める。動いている `curl` には SIGTERM を送る。列で待つ URL は、取らない。止めた取得は、何も保存せず、一時ファイルを消す。また `hold` されたら、もう一度取る。
- 取る間は、返事の前と同じく、セルを置かない。`lines` は nil を返し、`loaded` は偽である。
- `hold` は、いつも取得を始める。insert モードの間に打った途中の URL を `hold` しないのは、使い手である ([API](#api))。
- 保存したファイルは、消さない。
- ファイルの印は、保存したファイルで確かめる。ほかの nvim が同じ URL を取り直せば、印が変わり、新しい `id` で読み直す。

## ハイライトのグループ

- `NeovimGuiImage` を `{bold = true}` で定義する。印のグループは、link を使わず、自分の属性を 1 つ以上持つ。属性のないグループは、`ext_hlstate` の `info` に残らない (neovim-gui の D50)。
- 画像のセルの文字は、空白と結合文字である。bold でも、何も描かれない。GUI は、画像のセルの文字と線を描かない。
- colorscheme を読むと、`:hi clear` がグループを消す。`ColorScheme` の autocmd で、定義し直す。

## 既知の制限

- 1 列でも枠に収まらない細長い画像は、枠より高く置かれる。画像のファイルでは、全体を一度に見られない。
- 背の高い画像の大きさは、窓の高さで変わる。`:split` で窓が低くなると、画像は縮む。
- ファイルの変更を確かめるのは、[id と unload](#id-と-unload) の時機だけである。nvim を使っている間に別のプロセスが書き換えた画像は、使い手がその画像を `hold` し直すか、`:e` するか、ほかのアプリから戻るまで、前の画像のままである。
- 保存した URL の画像のファイルを、消さない。
- URL の画像は、`hold` された順に取る。先に取る URL を、使い手は選べない。URL の多い文書では、窓の中の画像が、窓から遠い画像より後に描かれることがある。
- `setup` の後に attach した GUI は見ない。
- このプラグインのほかに、同じ GUI に `id` を配るプラグインがあれば、`id` が重なりうる。約束は、`id` を分ける方法を決めていない。markdown-style.nvim は、`id` を配らない。

## 要件

確認方法の記号は、neovim-gui と同じである。G は自動のテスト、M は手動の確認である。

| ID | 要件 | 確認 |
|---|---|---|
| R1.1 | プラグインは、使う人が init.lua で `setup` を呼んだときだけ動く。GUI はプラグインを読み込まない。 | M |
| R1.2 | `setup` のときに、`vim.api.nvim__ns_set` がないか、`neovim_gui_image` が `"1"` で、セルの大きさの読める UI がなければ、プラグインは何もしない。`api` は nil である。画像のファイルは、nvim がそのまま読む。 | G |
| R2.1 | 約束の UI があれば、[画像のファイルを開く](#画像のファイルを開く) のパターンのファイルを開くと、空の行 1 つのバッファの、行 0 の下に画像が置かれる。バッファは変えられず、`:w` は失敗する。GUI が読めなければ、行 0 に GUI の `error` が書かれる。名前が `/` で始まらないバッファには、何もしない。 | G |
| R2.3 | 置き場所の幅と高さは、[置き場所](#置き場所) の式で、枠から決まる。各セルの文字列は、画像の `id`、置き場所の中の行と列、置き場所の幅を表す。画像のファイルは、窓ごとに、その窓の幅と高さで置かれる。 | G |
| R2.4 | どの `flush` でも、画像のセルの `id` は、GUI が読み終えて返事をした `id` である。API の使い手が `ImagePreviewChanged` の中で置き直せば、使い手のセルも同じである。 | G |
| R3.1 | GUI のチャンネルの `ChanInfo` の後、画像のファイルの画像は、新しいセルの大きさで置き直される。API の使い手には、GUI が持つ画像ごとに `ImagePreviewChanged` が起き、`lines` は新しいセルの大きさの行を返す。 | G |
| R3.2 | 窓の文字の幅か高さが変わった後、その窓の画像のファイルの画像は、新しい幅と高さで置き直される。 | G |
| R3.4 | colorscheme を読んだ後も、画像のセルは印を持つ。 | G |
| R4.1 | 同じパスか URL の画像は、バッファと窓がいくつあっても、1 回だけ load される。`id` は、プラグインが使う `id` と重ならず、unload した `id` は、すぐには配られない。 | G |
| R4.2 | 画像を持つバッファがなくなれば、その画像は unload される。読み込み中なら、返事を待たずに unload される。画像のファイルのバッファは unload したときに、API の使い手のバッファは `release` したときに、画像を手放す。 | G |
| R4.3 | ファイルが変わったら、新しい `id` で load される。返事までは古い画像が残り、返事の後に置き直され、その後で古い `id` が unload される。 | G |
| R5.1 | URL の画像は、`curl` でキャッシュのディレクトリに保存され、そのパスが load される。取れなければ、置かれない。1 つの nvim の中では、取れた URL を取り直さない。同時に動く `curl` は 4 つまでである。画像を持つバッファがなくなれば、その URL の取得は止まり、何も保存されない。 | G |
| R5.2 | どの画像も、GUI の読める形式なら、neovim-gui の上で描かれる。 | M |
| R6.1 | `setup` が約束を確かめられたら、`api` は 1 である。`hold` は、絶対パスか、`http` か `https` の URL の画像を返し、ほかの `src` では error を投げる。`lines` は、返事の後に、枠に収まる置き場所の `virt_lines` を返し、GUI が画像を持たないときと、枠の幅が 1 より小さいときは nil を返す。`loaded` は、GUI が画像を持つか読み込み中のときに真である。`error` は、GUI が最後の返事で読めなかった理由を返し、最初の返事の前と、読めた返事の後は nil を返す。`cell_size` は、GUI が最後に知らせたセルの幅と高さのポイント数を返す。画像のセルが変わると、古い `id` の unload の前に、`data.src` が `hold` の `src` の User autocmd `ImagePreviewChanged` が起きる。 | G |

R2.2 と R3.3 は、markdown の画像の要件だった。markdown-style.nvim に移した ([D1](#d1-markdown-の画像はmarkdown-stylenvim-が見つけて置く))。

## 判断

### 測定の条件

この節の測定は、次の条件で行った。

- 2026-12-05 に、Apple M2 Pro (Mac14,12)、macOS 27.0.1 で測った。
- nvim は 0.12.7 で、`--clean -n -i NONE --headless` で起動した。
- 測るためのスクリプトは一時的なもので、コミットしていない。

### D1 markdown の画像は、markdown-style.nvim が見つけて置く

初めは、このプラグインが、markdown の画像を見つけて置いた。そのときは、markdown の `![](...)` を見つける方法を、2 つ考えた。

- 案 A は、このプラグインが、treesitter で自分で見つける。
- 案 B は、markdown-style.nvim が見つけ、このプラグインの API を呼んで置かせる。

案 A を選んだ。

- GUI の約束では、画像のファイルを開く場合と、markdown の中の画像の違いは、プラグインの中にしかない。案 A では、その違いがこのプラグインの中に収まる。
- markdown-style.nvim は、画像の約束がなくても動く。案 B では、markdown-style.nvim が、自分の目的でない画像のために、このプラグインの API に依存する。2 つのリポジトリの版を合わせることになる。
- 案 B では、markdown-style.nvim を使わない人は、markdown の画像を見られない。
- 2 つのプラグインは、同じバッファに、別の namespace で extmark を置く。どちらも、相手の extmark を読まない。

案 A の読み方は、測って決めた。5000 行の markdown を使った。1000 個の節の各々が、見出し、太字とリンクとコードを持つ段落、リストの項目、本文か画像の行、空行からなる。画像は 50 個、`(inline)` のノードは 3000 個である。

| 読み方 | 1 文字足した後の時間 | 回数 |
|---|---|---|
| injection を含む木の全体を parse し、`markdown_inline` のすべての木を query する | 29.3 から 86.6 ms | 5 |
| 変わった行の範囲だけ injection を parse し、その範囲の木を query する | 13.3 から 24.4 ms | 5 |
| `markdown` の木だけを parse する | 5.8 から 14.4 ms | 5 |
| すべての行から `![` を探す | 0.17 から 0.33 ms | 5 |
| `![` を含む 50 個の `(inline)` を、`markdown_inline` の string parser で parse して query する | 1.2 から 3.9 ms | 5 |

- 範囲を限った injection の parse も遅い。`markdown_inline` の木は `(inline)` ごとに 1 つあり、範囲の木を探すのに、3000 個の木を見るからである。
- そこで、`markdown` の木だけを parse し、変わった範囲の `(inline)` のうち `![` を含むものだけを、string parser で読んだ。
- `markdown` の木の parse は、nvim の treesitter の highlighter も、描くたびに行う。markdown-style.nvim も、同じ時機に parse する。先に parse された木は、使い回される。このプラグインが足す時間は、主に、変わった `(inline)` の string parser であった。足す時間は、測らなかった。

後に、markdown の画像は、markdown-style.nvim が見つけ、自分の `virt_lines` に置くことにした ([issue #6](https://github.com/gitusp/image-preview.nvim/issues/6))。markdown のバッファの縦の並びは、1 つのプラグインが持つべきだからである。見出しの予約行、H1 と H2 の罫線の行、表と mermaid の描いたブロックは、どれも markdown-style.nvim の `virt_lines` である。2 つのプラグインが近くの行に `virt_lines` を置くと、どちらも相手の行数を知らない。

- 同じ行に 2 つのプラグインの `virt_lines` があると、nvim 0.12.7 は extmark の列の順で描く。どちらも 0 列に置くので、H1 と H2 の行の中の画像と、見出しの下の罫線の行の順は、決まらなかった。
- [issue #4](https://github.com/gitusp/image-preview.nvim/issues/4)。大きい見出しのすぐ上の、折り返す画像の行では、窓に収めた画像の全体が、どの位置でも見えなかった。このプラグインは、見出しの予約行を知らなかったからである。markdown-style.nvim の大きい見出しは、行の上に予約行を 1 行置く。画像の行が折り返し、次の行を窓の先頭にすると、nvim が topline の上に描く行のうち、予約行の 1 行だけ、置き場所の行が減る。窓の文字の高さが 12 行で、2 行に折り返す画像の行のすぐ下に `# Heading` があると、11 行の置き場所のうち、どの位置でも 10 行しか見えなかった。2026-12-06 に、nvim 0.12.7 で、[テスト](#自動のテスト) の偽の GUI に 2 つのプラグインを読み込んで、1 回確かめた。
- 表のセルの中の画像も、同じ理由で、markdown-style.nvim が置く。表を `virt_lines` で描くのは、markdown-style.nvim だからである。表の中の画像は、後で扱う。
- 画像の大きさを `<img width>` で決めるには、markdown の中の HTML を読むことになる。HTML を読むのは、markdown を描く側である。

案 B と違い、置くのも markdown-style.nvim である。このプラグインが markdown のバッファに extmark を置く限り、上の競合は残るからである。このプラグインは、GUI の約束を扱う部分を、[API](#api) で出す。

初めの理由は、次のように変わった。

- 画像のファイルと markdown の画像の違いは、2 つのプラグインに分かれた。GUI の約束を扱うのは、今もこのプラグインだけである。
- markdown-style.nvim は、`api` が 1 のときだけ画像を置く。画像の約束がなければ、今までどおり動く。2 つのリポジトリの版は、`api` で合わせる ([API](#api))。
- markdown-style.nvim を使わない人は、markdown の画像を見られない。この不便は、受け入れた。
- 2 つのプラグインが互いの extmark を読まないことが、上の競合の元であった。

### D2 画像のファイルは、空の行 1 つの下に描く

画像のファイルを開いたバッファは、空の行 1 つで、画像はその行の下に置く。

- 画像の上の行には、カーソルがいる。行は空なので、何も描かれない。
- `virt_lines_above` で行 0 の上に置くと、空の行も見えない。しかし、nvim 0.12.7 は、'topfill' が 0 なら、topline の `virt_lines_above` を描かない。markdown-style.nvim は、見出しの予約行のために、'topfill' を直す仕組みを持つ。1 行のために、同じ仕組みは作らない。
- 行に、ファイルの名前と大きさを書くことも考えた。名前は、statusline にある。大きさは、GUI が返すポイント数しかわからない。ポイント数は、使う人が知るピクセル数と違う。
- 読めなかったときだけ、行に GUI の `error` を書く。最初は `vim.notify` の警告にした。テストの 60 列の画面では、長いパスを含む警告が 3 行に折り返し、`Press ENTER` のプロンプトで nvim が止まった。行に書けば、プロンプトは出ず、バッファを出す間は読める。
- 'buftype' を `nofile` にすると、nvim はバッファの名前をファイルとして扱わない。`nowrite` なら、名前はファイルのままで、`:e` で読み直せ、`:w` は失敗する。
- 約束の UI がなければ、`BufReadCmd` を作らない。nvim は、ファイルをそのまま読む。`BufReadCmd` の中で、nvim と同じ読み方を真似ることはしない。

### D3 id は順に配り、画像はバッファを閉じるまで持つ

`id` は、0 から順に配り、使っている `id` を飛ばす。

- 約束では、unload の後に、同じ `id` をすぐ load してよい。しかし、unload の前に GUI が送った返事は、unload の後に届く。すぐ同じ `id` を配ると、その返事を、新しい画像の返事と取り違える。
- 順に配れば、同じ `id` は、ほかの 12543 個を配るまで戻らない。

画像を unload する時機を、2 つ比べた。

- 時機 A は、どのバッファの文字も参照しなくなったときである。
- 時機 B は、画像を参照したバッファを、すべて閉じたときである。

時機 B を選んだ。

- 時機 A では、`dd` の後の `u` と `p` で、画像を読み直す。読み直す間は、画像の行がなくなり、下の文字が上がる。返事の後に、また下がる。
- 時機 B では、消した画像を、GUI がバッファを閉じるまで持つ。持つのは、そのバッファで参照したことのある画像だけである。
- 窓に出ていないバッファも、画像を持つ。`:bnext` で戻ったときに、画像を読み直さない。nvim も、隠れたバッファの文字を持つ。

markdown の画像を markdown-style.nvim に移した後は ([D1](#d1-markdown-の画像はmarkdown-stylenvim-が見つけて置く))、markdown の画像に時機 B を守るのは、markdown-style.nvim である。

- このプラグインは、使い手が `release` するまで、画像を持つ ([D8](#d8-api-の画像は持つ使い手が手放す))。
- 使い手が時機 B を守れるように、API に `loaded` を置いた ([D6](#d6-api-の-lines-は枠を受け取りその中の置き場所を返す))。markdown-style.nvim は、文字が参照しなくなった画像のうち、`loaded` が偽のものだけをすぐに手放す。
- 画像のファイルのバッファは、`BufUnload` で手放す。

### D4 URL の画像は、curl でキャッシュのディレクトリに保存する

URL の画像は、`vim.system` で `curl` を動かし、`stdpath("cache")` の下に保存して、そのパスを load する。neovim-gui の D59 のとおり、GUI はパスのファイルだけを読む。

- `curl` は、macOS に入っている。nvim は、HTTP の client を持たない。neovim-gui は macOS で動くので、`curl` がないときは扱わない。
- 保存するファイルに、拡張子は付けない。ImageIO は、ファイルの中身で形式を決める。拡張子のない PNG を、ImageIO を使う `sips` で読めた。2026-12-05 に、1 回である。
- 1 つの nvim の中では、同じ URL を 1 回だけ取る。画像を閉じて開き直すたびに、取り直さない。
- nvim を起動し直したら、取り直す。保存したファイルが古いかを、プラグインは知れないからである。
- API の使い手が URL を `hold` すると、プラグインは、その URL に接続する。markdown の画像では、接続先は markdown を書いた人が決める。README に書く。
- 同時に動く `curl` の上限の 4 は、接続先ごとの数ではなく、すべての接続先を合わせた数である。4 は、測って決めた数ではない。このリポジトリの issue #1 の案の数である。
- 取得を待つ呼び手の一覧は、持たない。1 つの URL の画像は 1 つで、その画像を持つバッファの一覧が、URL がまだ要るかを決めるからである。バッファがなくなって画像を手放すときに、取得を止める。
- URL の画像を取りに行かない設定と、文書ごとに取るかを決める仕組みは、作らない。接続先を限る仕組みも、作らない。名前を解くのも redirect を追うのも `curl` なので、プラグインは本当の接続先を確かめられない。2026-12-07 に決めた。どの URL を `hold` するかは、使い手が決める。

### D5 背の高い画像は、置き場所の幅を減らして窓に収める

窓より背の高い画像は、置き場所の全体を一度に見られない。nvim が、窓に文字の行を 1 行は残すからである。そこで、置き場所の高さ R が枠の高さを超えないように、置き場所の幅 C を減らす ([置き場所](#置き場所))。画像のファイルのバッファの枠の高さは、窓の文字の高さ − 1 行である。

この判断は、初めは neovim-gui の D60 に書いた。そのときは、GUI の約束が C の選び方まで決めていた。後に、neovim-gui は C の選び方を約束から外し、この判断と測定をこの節に移した。GUI は窓を知らず、どの C の置き場所も同じ規則で描くからである。

nvim が置き場所のどの行を描くかを、プローブで確かめた。[測定の条件](#測定の条件) と違うのは、次の点である。

- 2026-12-06 に、nvim 0.12.7 を `--embed --clean -n -i NONE` で起動した。
- `{ext_linegrid = true, ext_hlstate = true, rgb = true}` で、30 × 12 の grid として attach した。窓の文字の行は 10 行、セルは 7 × 14 ポイントである。
- 置き場所は、このプラグインで置き、load には偽の GUI が返事をした。10 × 50 の行は、式から fit の項を外して測った。各 1 回である。
- 10 × 50 は 70 × 700 ポイントの画像、9 × 9 は 280 × 560 ポイントの画像の置き場所である。どちらも、画像の行の下に置き、`<C-e>` と `<C-y>` で送った。

| 置き場所 | 画像の行の画面の行数 | 次の行の画面の行数 | 画像の行を窓の先頭にする | 次の行を窓の先頭にする |
|---|---|---|---|---|
| 10 × 50 | 1 | 1 | 行 0 から 8 が見える | 行 41 から 49 が見える |
| 9 × 9 | 1 | 1 | 行 0 から 8 が見える | 行 0 から 8 が見える |
| 9 × 9 | 2 | 1 | 行 0 から 7 が見える | 行 0 から 8 が見える |
| 9 × 9 | 2 | 2 | 行 0 から 7 が見える | 行 1 から 8 が見える |

- 10 × 50 の行 9 から 40 は、どの位置でも見えなかった。
- 画像の行が窓の先頭にあると、その下に、窓の文字の高さ − 画像の行の画面の行数の行が見える。
- 次の行が窓の先頭にあると、その上に、窓の文字の高さ − 次の行の画面の行数の行が見える。次の行の上にほかの `virt_lines` があると、その行数だけ減る ([D1](#d1-markdown-の画像はmarkdown-stylenvim-が見つけて置く))。
- そのため、R が窓の文字の高さ − 1 以下なら、画像の行が折り返さなければ、画像の行を窓の先頭にすると全体が見える。
- 画像の行が折り返しても、次の行が折り返さず、その上にほかの `virt_lines` がなければ、次の行を窓の先頭にすると全体が見える。
- 両方が折り返すと、1 行が見えない。そのために、すべての画像を窓の文字の高さ − 2 行にはしない。折り返さない多くの場合に、画像が 1 行分小さくなるからである。
- 画像の行が折り返すかと、次の行の上の `virt_lines` を知るのは、API の使い手である。そのため、`lines` は枠を受け取る ([D6](#d6-api-の-lines-は枠を受け取りその中の置き場所を返す))。markdown-style.nvim は、窓の文字の高さ − 1 行から、画像の行のすぐ下の見出しの予約行を引いた高さを、枠の高さにする。

R を減らすには、C を減らす。

- GUI は、描く幅を C と自然な幅から決め、描く高さを縦横の比から決める。C を減らせば、画像は縦横の比を保ったまま低くなる。
- R だけを減らすと、画像の下が切れる。
- GUI は窓を知らないので (neovim-gui の D55)、GUI が窓の高さに縮めることはできない。

代わりに、次のことが起きる。

- 画像の大きさが、窓の高さで変わる。`:split`、`:resize`、'cmdheight'、'winbar' で、画像が縮んだり戻ったりする。窓の文字の高さが変わったら、置き直す ([置き直す時機](#置き直す時機))。
- 縦に長い画像は、小さく描かれる。GUI は、縮めた文字を mipmap から描く (neovim-gui の D58)。
- 1 列でも窓に収まらない細長い画像は、全体を一度に見られない。

### D6 API の lines は、枠を受け取り、その中の置き場所を返す

[issue #6](https://github.com/gitusp/image-preview.nvim/issues/6) の案では、`cols(img)` が自然な幅の列数を返し、使い手が C を選んで `lines(img, cols)` に渡した。使い手は、`img.shown` で `id` と自然な大きさも読めた。

`lines(img, width, height)` で枠を受け取り、その中の最も広い C を、このプラグインが選ぶことにした。

- D5 の fit が、1 か所にある。画像のファイルのバッファも、`lines` と同じ関数で C を選ぶ。案の形では、使い手が fit を写すことになる。
- 使い手が選ぶのは、枠だけである。markdown-style.nvim は、窓の文字の幅と、窓の文字の高さ − 1 行から画像の行のすぐ下の見出しの予約行を引いた高さを渡す。

ほかの形も、次のように決めた。

- `img.shown` は、API に入れない。枠を渡せば、使い手は `id` も自然な大きさも要らない。`lines` が nil なら、まだ置けない。
- `loaded` を入れた。使い手は、D3 の時機 B を守る。そのためには、GUI が画像を持つか読み込み中かを知る必要がある。`lines` は、読み込み中も nil なので、GUI が持たない画像と見分けられない。
- 案では、autocmd の `data` は `{key = src}` だった。`key` は、このプラグインの中の名前である。使い手が `hold` に渡した言葉と同じ、`data.src` にした。

### D7 セルが変わったことは、User autocmd で、古い id の unload の前に知らせる

知らせ方を、2 つ比べた。

- 案 A は、User autocmd `ImagePreviewChanged` である。
- 案 B は、使い手が登録する callback である。

案 A を選んだ。

- 登録が要らない。使い手がいくつあっても、各々が autocmd を作るだけである。
- 案 B では、登録と解除の API が要る。

知らせる時機は、返事を扱う中で、古い `id` を unload する前である。ファイルの変更と、セルの大きさの変更も同じである。

- 使い手が autocmd の中で置き直せば、unload した `id` のセルは、どの `flush` にも出ない。
- 2026-12-07 に、使い捨てのシナリオで確かめた。使い手が autocmd の中で置き直すと、`flush` ごとの監査は通り、古い `id` は、置き直しの後に unload された。1 回である。
- `event` のシナリオは、autocmd の中で置き直す使い手が、ファイルの変更、セルの大きさの変更、ファイルの削除を通して、監査を通ることを確かめる。autocmd と unload の順も確かめる。`CONSUMER` は、autocmd の中で置き直す前に、`redraw!` で `flush` させる。この `flush` には、autocmd が来たときのセルが描かれる。このプラグインが先に unload するように順を入れ替えると、`event` は、手順 6 の監査 2 で失敗した。`redraw!` がなければ、入れ替えた順でも `event` は通った。今の順では、25 個のシナリオがすべて通った。2026-12-07 に、1 回ずつ確かめた。
- URL の取得に失敗しても、知らせない。セルは変わらないからである。`loaded` は、取得の間も、失敗の後も偽である。

### D8 API の画像は、持つ使い手が手放す

前は、このプラグインが、markdown のバッファを unload したときに、その画像を手放していた。API の使い手のバッファを unload したときも、このプラグインが手放すかを考えた。

手放さないことにした。

- 使い手の extmark を知るのは、使い手だけである。このプラグインが先に手放すと、unload した `id` のセルが、1 つの `flush` の間残る。
- 使い手は、セルを消してから `release` を呼ぶ。markdown-style.nvim は、バッファをやめるときに、すべての画像を手放す。バッファの unload、wipe、filetype の変更が、これに当たる。
- このプラグインの `BufUnload` は、画像のファイルのバッファだけを扱う。
- 使い手が手放さなければ、GUI は画像を持ち続ける。

### D9 API に関数を足しても、api は 1 のままにする

[issue #8](https://github.com/gitusp/image-preview.nvim/issues/8) で、API に `error` を足した。そのときに、`api` を 2 に上げるかを考えた。

上げないことにした。

- markdown-style.nvim は、`api` が 1 のときだけ、markdown の画像を置く (`lua/markdown_style/image.lua` の `M.api`)。`api` を 2 に上げると、マージ済みの markdown-style.nvim は、markdown の画像を置かなくなる。
- 関数を足しても、今ある関数の使い方は変わらない。前からの使い手は、そのまま動く。
- 足した関数を使う使い手は、`ip.error ~= nil` のように、その関数があるかを確かめる。関数のない古い版と組めば、その関数なしで動く。
- `api` を変えるのは、今ある関数の意味が変わるときだけである。そのときは、前からの使い手が、新しい版を API のない版と同じに扱う。
- markdown-style.nvim の [#52](https://github.com/gitusp/markdown-style.nvim/issues/52) で足す大きさの API も、この決まりに従う。

### D10 GUI が読めなかった理由は、error(img) で読む

issue #8 の案は、関数 `error(img)` と、`lines` の 2 つ目の戻り値だった。`error(img)` を選んだ。

- 理由は、画像のものである。枠には依らない。`lines` は、GUI が画像を持たないときと、枠の幅が 1 より小さいときにも nil を返す。2 つ目の戻り値にすると、理由を読むだけのために、枠を渡すことになる。
- `loaded(img)` と同じく、画像を受け取る関数である。
- 返すのは、返事の `error` の文字列のままである。画像のファイルのバッファは、行 0 に書くときに、改行を空白にする。どう見せるかは、書く側が決める。
- 理由が変わるのは、返事が届いたときだけである。返事が届くと、いつも `ImagePreviewChanged` が起きる。使い手は、その中で読み直す。
- URL の取得に失敗したときは、nil である。GUI は、その画像を読んでいない。`loaded` も偽である。

### D11 画像のファイルのバッファは、公開の API だけで置く

[#7](https://github.com/gitusp/image-preview.nvim/pull/7) の後の `layout.lua` は、API の土台と、画像のファイルのバッファの部分を持っていた。画像のファイルのバッファの部分は、公開の API を通らず、中のモジュールを使っていた。issue #8 で、土台を `images.lua` の `start` に移して `setup` から呼び、画像のファイルのバッファを API の使い手にした。

- API で足りることを、このリポジトリの中で示せる。ほかの使い手は、markdown-style.nvim だけである。
- 返事とセルの大きさの変更を知らせる道は、`ImagePreviewChanged` の 1 つになった。中の hook の `images.on_change` を消した。
- 別のプラグインに分けたくなったら、`layout.lua` を動かせば済む。`layout.lua` は、`require("image_preview")` だけを使う。

別のリポジトリには、分けなかった。

- 画像のファイルのバッファは、`BufReadCmd` で開き、'buftype' を `nowrite` にする。そのバッファは、このプラグインだけが持つ。[#6](https://github.com/gitusp/image-preview.nvim/issues/6) の動機だった、1 つのバッファの縦の並びの取り合いは起きない。
- 分けると、リポジトリと、テストの道具と、固定するコミットが、1 組ずつ増える。PNG を開くだけで、プラグインが 2 つ要る。

公開の `hold` に替えると、名前が `/` で始まらないバッファで、error が投げられる。中の `hold` は、そういう名前も受け取っていた。

- zip.vim の `zipfile://` の名前で、`*.png` の `BufReadCmd` が起きることを確かめた ([画像のファイルを開く](#画像のファイルを開く))。前の版では、zip.vim が読んだ中身を空の行で上書きし、'buftype' を `nowrite` にしていた。ファイルがないので、画像は置かれなかった。2026-12-07 に、テストの道具の順で、1 回確かめた。
- パターンを `/*.png` にした。名前が `/` で始まらないバッファは、このプラグインがないときと同じく、nvim とほかのプラグインが読む。zip の中の PNG は、zip.vim が読んだ中身の文字が見える。
- 中の `hold` を呼んで、前の動きを残すことはしなかった。画像は置かれず、zip.vim の読んだ中身を消すだけだからである。

画像のファイルのバッファのビューは、置いた `id`、C、R を覚えない。前は、これが同じなら extmark を変えず、nvim に描き直させなかった。使い手は `id` を読めないので、この比べをやめ、置き直すたびに `lines` を置く。比べをやめても、前からの 25 個のシナリオで、各手順の後の画面は、前の版と同じだった。2026-12-07 に、2 回確かめた。nvim は、前の画面と比べて変わったセルだけを GUI に送るので、同じ行を置き直しても、GUI には何も届かないと考える。

- `flush` の数も、`curl` の速さで変わる `cancel` と `queue` のほかは、前の版と同じだった。ただし、全部のシナリオを 5 回動かすと、1 回だけ、`wide` の `flush` が 8 から 7 に減った。`wide` だけを 24 回動かすと、どれも 8 だった。前の版の `wide` は、27 回とも 8 だった。
- 比べをやめると、extmark を置く回数は増える。`flush` が減ったのは、時機の揺れと考える。どの `flush` も、監査を通った。

### D12 使い手も GUI も作らない状態は、扱わない

2026-12-07 に、コードの全体を見直し、使い手も、約束に従う GUI も作らない状態を扱う分岐を除いた。使い手は、markdown-style.nvim と、画像のファイルのバッファである。

- 返事は、約束のとおり、`error` か、正の大きさを持つ。どちらもない返事を扱う分岐を除いた。
- すべての `id` が使われていれば、error を投げる。画像 1 つが使う `id` は、GUI が持つものと、読み込み中のものの、多くても 2 つである。使い切るには、少なくとも 6272 個の画像を同時に持つことになる。
- URL の取得は、画像を作るときに始める。画像は、取得の状態を持たない。`release` は、ファイルのまだない画像の取得を止める。
- `FocusGained` とセルの大きさの変更は、画像の表をそのまま回る。markdown-style.nvim は、`ImagePreviewChanged` の中で行を置き直すだけで、`hold` も `release` もしない。
- `curl` がないときは扱わない。neovim-gui は macOS で動き、macOS には `/usr/bin/curl` がある。
- セルの大きさが有限かは確かめない。
- nvim 0.12 のどの UI も、チャンネルを持つ。`chan` を確かめずに読む。
- 窓のビューは、窓が画像のファイルのバッファを出す間だけある。ビューは、いつも大きさと画像を持つ。
- `load` と返事は、セルを変え、`ImagePreviewChanged` を起こし、古い `id` を unload する。この順を、1 つの関数にまとめた ([D7](#d7-セルが変わったことはuser-autocmd-で古い-id-の-unload-の前に知らせる))。
- `lines` は、セルごとの文字列を作らない。行は、セルの頭を区切りにして、`table.concat` で尾をつなぐ。前と同じ文字列になることを、`id`、C、R の 240 通りで確かめた。

止めた `curl` の `signal` を見る確かめは、残した。除いた版では、プラグインの外から `pkill -TERM` で止めた `curl` を、取れたとした。100 KB のうち 4096 byte のファイルを保存し、その nvim の中では取り直さなかった。2026-12-07 に、返事を途中で止めるサーバーで、1 回確かめた。前の版は、取れなかったとした。

置き直すイベントは、残した。`on_end` だけで置く版も試した。25 個のシナリオで、`flush` ごとの画面と数は、前の版と同じだった。`curl` の速さで変わる `cancel` と `queue` は、比べなかった。しかし、GUI に送る byte が増えた。nvim が、同じ `flush` の前に、窓をもう一度描くからと考える。

| 1 回の操作 | 前の版の byte | `on_end` だけの版の byte |
|---|---|---|
| `:vertical resize` | 58880 | 84968 |
| `:set number!` | 23171 | 45536 |
| `:buffer` で画像のファイルを出す | 22508 | 22706 |

前の版と、この判断の後の版を、次の条件で測った。

- [測定の条件](#測定の条件) の機械で、2026-12-07 に測った。
- テストの偽の GUI を、160 × 48 の grid として attach した。窓は、1400 × 700 ポイントの同じ画像のファイルを出す左右の 2 つと、下の文字の 1 つである。API で、ほかに 400 個の画像を持った。
- 2 つの版を、交互に動かした。数は中央値で、括弧の中は範囲である。
- 時間は、nvim の中の `vim.uv.hrtime` と、`getrusage` の nvim の CPU 時間である。macOS の `mediaanalysisd` が 1 つのコアを使っていて、止められなかった。交互に動かしたので、2 つの版は同じ負荷を受けた。
- 同じ版を 2 つ並べて、5 回ずつ動かすと、中央値の差は 4% までであった。範囲は、`lines` などの時間で中央値の ±10% ほど、CPU 時間で ±40% ほどであった。

| 測ったもの | 回数 | 前の版 | 後の版 |
|---|---|---|---|
| `lines` の 150 × 38 の置き場所 1 つ | 5 | 225 µs (224 から 228) | 66 µs (65 から 67) |
| `redraw!` 1 回 | 5 | 771 µs (768 から 779) | 770 µs (767 から 775) |
| 401 個の画像の `FocusGained` | 5 | 804 µs (796 から 819) | 792 µs (783 から 806) |
| `hold` と `release` 1 組 | 5 | 4.2 µs (3.9 から 4.6) | 4.2 µs (3.7 から 5.5) |
| `:vertical resize` の CPU 時間 | 8 | 3.35 ms (3.07 から 4.73) | 3.10 ms (2.87 から 4.66) |
| `:set number!` の CPU 時間 | 8 | 3.77 ms (3.43 から 5.09) | 3.55 ms (2.33 から 4.65) |
| `:buffer` で画像のファイルを出す CPU 時間 | 8 | 3.27 ms (2.36 から 4.91) | 3.25 ms (2.27 から 3.68) |
| セルの大きさの変更の CPU 時間 | 8 | 4.88 ms (4.18 から 8.23) | 5.30 ms (4.41 から 7.32) |
| カーソルの移動の CPU 時間 | 8 | 0.47 ms (0.33 から 0.64) | 0.48 ms (0.40 から 0.55) |

- `lines` は、3.4 倍速くなった。範囲は重ならない。
- ほかは、測れる差がない。範囲が重なる。
- `:vertical resize` 1 回で置き直すセルは、2 つの窓で 3024 個である。`lines` の差は、セル 1 つで 0.028 µs なので、1 回で約 80 µs、CPU 時間の 3% ほどと見積もる。CPU 時間の揺れより小さい。
- GUI に送る byte と `flush` の数は、どの操作でも、どの回でも、前の版と同じだった。load と unload の数も同じだった。

### D13 セルの大きさは、cell_size() で使い手に渡す

[issue #10](https://github.com/gitusp/image-preview.nvim/issues/10) で、API に `cell_size` を足した。markdown-style.nvim の [#52](https://github.com/gitusp/markdown-style.nvim/issues/52) は、`<img>` の `width` と `height` で画像の大きさを決める。この値は CSS の画素である。`lines` の枠は、列と行である。画素を列と行に直すには、セルの大きさが要る。セルの大きさを知るのは、このプラグインだけである。

2 つの形を比べた。

- 案 A は、セルの幅と高さのポイント数を返す `cell_size()` である。画素を列と行に直す式は、使い手が持つ。
- 案 B は、画素の枠を受け取る関数である。画素の値は、このプラグインが列と行に直す。

案 A を選んだ。

- `width` は、`%` の値も取る。窓の幅からの割合である。案 B では、画素の値はこのプラグインが直し、`%` の値は使い手が直す。1 つの属性の単位の扱いが、2 つのプラグインに分かれる。
- HTML の値を読むのは、使い手である。その値を列と行に直す式も、同じ使い手が持つ。
- `lines` は、今のまま、列と行の枠を受け取る。D5 の fit は、1 か所のままである。

次のように扱う。

- 返すのは、GUI がチャンネルの属性で最後に知らせた値である。ほかのチャンネルの `ChanInfo` と、読めない値では変わらない。
- セルの大きさが変わると、GUI が持つ画像ごとに `ImagePreviewChanged` が起きる。`cell_size` は、そのときにはもう新しい大きさを返す。使い手は、その中で読み直す。
- `api` は 1 のままである ([D9](#d9-api-に関数を足してもapi-は-1-のままにする))。使い手は、`cell_size` があるかを確かめてから呼ぶ。markdown-style.nvim は、`cell_size` のない版と組むと、画素の `width` と `height` を使わない。どちらのプラグインを先に更新しても動く。

## テスト

### 自動のテスト

テストは、headless の nvim に、偽の GUI を attach して確かめる。GUI の実装は使わない。期待値の画面は記録しない。どの `flush` も監査を通ることと、手で書いた probe を確かめる。

```toml
description = "画像のファイルを開く"
requirements = ["R2.1", "R2.3"]
size = [60, 20]
open = "a.png"

[files]
"a.png" = { png = [560, 336], dpi = 144 }

[[probe]]
step = 0
images = [{ file = "a.png", row = 1, col = 0, cols = 40, rows = 12 }]
```

- nvim は、`nvim --embed --clean -n -i NONE` で起動する。`--cmd` で、リポジトリを 'runtimepath' の先頭に足す。パスは、環境変数で渡し、Lua の `vim.opt` で足す。
- `HOME`、`TMPDIR`、`XDG_*` は、テストごとの一時ディレクトリにする。`stdpath("cache")` も、その中になる。
- 手順 0 は、neovim-gui の起動と同じ要求を送る。`nvim_set_client_info` の名前は `neovim-gui`、`attributes` は `{neovim_gui_scale = "1", neovim_gui_image = "1", neovim_gui_cell_width = "7", neovim_gui_cell_height = "14"}` である。`nvim_ui_attach` は `{ext_linegrid = true, ext_hlstate = true, rgb = true}` で送る。続けて、`before` の Lua と `setup` を `nvim_exec_lua` で動かし、API の使い手 `CONSUMER` を読み込み、`open` のファイルを開く。
- `attributes` を書くと、その値を送る。
- `[files]` のファイルを、nvim の作業ディレクトリに作る。`{png = [w, h], dpi = d}` は、その大きさと DPI の PNG である。`dpi` がなければ、`pHYs` を書かない。文字列は、そのままの中身である。`write` の手順の `{delete = true}` は、ファイルを消す。
- 中身と、手順と probe の Lua と文字列と、probe の `equals` の値の `{dir}` は nvim の作業ディレクトリに、`{server}` はテストの HTTP のサーバーの URL に置き換える。`equals` のリストは、要素ごとに置き換える。文字列でない値は、そのままである。
- テストの道具は、`127.0.0.1` で HTTP のサーバーを動かし、作業ディレクトリの下の `www` を出す。サーバーは、要求が届いたときに、返事の前に、そのパスを覚える。
- シナリオに `stall = true` を書くと、サーバーは、`serve` の手順まで、どの要求にも返事をしない。返事の前に接続を切られても、エラーにしない。プラグインが止めた `curl` は、接続を切るからである。
- 手順は、要求への返事が届き、その後 nvim が 200 ms 何も書かなくなったら終わる。返事が 10 秒届かないか、nvim が 10 秒書き続ければ、テストは失敗する。
- テストの nvim は、手順が終わったら終了させる。

どのシナリオも、`setup` の後に、`tests/run.py` の `CONSUMER` を読み込む。markdown-style.nvim の代わりの、小さな API の使い手である。手順の `lua` は、グローバルの `consumer` を使う。

- `consumer.hold(src, ...)` は、今のバッファで各 `src` を `hold` し、そのバッファの行 0 の下に置く。画像は、`hold` した順に縦に並ぶ。各画像の枠は、そのバッファの窓の文字の幅と、窓の文字の高さ − 1 行である。
- User autocmd `ImagePreviewChanged` で、`data.src` を `consumer.events` に足し、`redraw!` で `flush` させてから、置き直す。この `flush` で、autocmd が来たときに、古い `id` を GUI がまだ持っていることを監査する ([D7](#d7-セルが変わったことはuser-autocmd-で古い-id-の-unload-の前に知らせる))。
- `consumer.placed` は、セルを置いた画像の数である。URL の画像を待つ `wait` の手順に使う。
- `consumer.release()` は、セルを消してから、すべての画像を手放し、手放した画像を返す。

偽の GUI は、nvim が送ったメッセージを、届いた順に 1 つずつ扱う。

- `neovim_gui_image_load` を受け取ったら、約束の順に扱う。その `id` を持つか読み込み中なら、`error` の返事をする。`path` が絶対パスでなければ、`error` の返事をする。それ以外なら、読み込み中にする。
- 読むのは PNG だけである。`IHDR` の大きさと、`pHYs` の DPI から、自然な大きさのポイント数を計算する。ほかのファイルとないファイルは、`error` の返事をする。
- `pHYs` の DPI は、ImageIO と同じく、整数に丸める。1 m あたり 5669 ピクセルは 143.99 DPI だが、`sips` は 144 DPI と読んだ。4000 ピクセルは 101.6 DPI で、`sips` は 102 DPI と読んだ。2026-12-05 に、5 つの値で 1 回ずつ確かめた。
- 返事は、`nvim_exec_autocmds("User", {pattern = "NeovimGuiImage", data = ...})` の要求である。読めたら、`id` を持つ画像にしてから送る。
- 既定では、load を受け取ったその場で返事をする。シナリオに `hold = true` を書くと、返事を溜め、`release` の手順で送る。溜めている間に unload を受け取った `id` は、返事をせずに捨てる。
- `neovim_gui_image_unload` を受け取ったら、その `id` を手放す。
- redraw の通知は、grid に再生する。`hl_attr_define` の `info` に `hi_name` が `NeovimGuiImage` の要素があれば、その hl は画像の印を持つ。

`flush` のたびに、次の監査をする。

1. 画像の印のあるセルの文字列は、空白 1 つと、U+0300 から U+036F の結合文字 8 つである。c は C より小さい。
2. 画像の印のあるセルの `id` は、偽の GUI がそのとき持つ `id` か、持った後に unload した `id` である。unload した `id` は、unload の前の最後の `flush` か、その後の `flush` で、画面にセルがなかったものに限る。返事の前の `id` と、画面にセルがある間に unload した `id` は、これで見つかる。
3. 印のないセルが、画像のセルの文字列を持たない。印のグループが消えると、これで見つかる。
4. 同じ行の、隣り合う画像のセルは、同じ `id`、同じ r、同じ C なら、c が 1 つずつ増える。
5. 同じ置き場所の、見えている行の r は、続いている。置き場所は、`id` と、grid の上の行 0、列 0 の位置で見分ける。

- 監査に失敗した `flush` があれば、テストは失敗する。
- 手順の後に、`v:errmsg` を読んで空にする。空でなければ、テストは失敗する。
- 手順の後に、grid のカーソルが、今の窓の行にあることを確かめる。cmdline のモードでは確かめない。画像の行で、カーソルが窓の外に押し出されていないことを見る。
- `[[probe]]` は、その手順の後に nvim が静かになったときに確かめる。

| キー | 確かめること |
|---|---|
| `images` | grid の上の置き場所の一覧。各要素は、`file`、`row`、`col`、`cols`、`rows` を持つ。`row` と `col` は、置き場所の行 0、列 0 の grid の位置で、見えていなくてもよい。`cols` は C、`rows` は見えている行の数である。`file` は、偽の GUI が読んだパスの、作業ディレクトリからのパスである。`file` を書かなければ比べない |
| `held` | 偽の GUI が持つ画像のファイルの一覧 |
| `loads` | それまでに受け取った load の数 |
| `ids` | それまでに受け取った load の `id` の列 |
| `unloads` | それまでに受け取った unload の `id`。順は比べない |
| `requests` | テストのサーバーが受けた要求のパス。順は比べない |
| `concurrent` | シナリオの始めから、テストのサーバーが同時に受けていた要求の数の最大。要求が届いてから、返事を書き終えるまでを数える |
| `marked` | 画像の印のあるセルの数 |
| `screen` | `row` の行の文字列。行の末尾の空白は除く |
| `cursor` | grid のカーソル |
| `lua`、`equals` | Lua のコードの返す値。`equals` の `{dir}` と `{server}` も置き換える |

手順の種類は、次のとおりである。

| キー | 動作 |
|---|---|
| `input` | `nvim_input` |
| `command` | `nvim_command` |
| `lua` | `nvim_exec_lua` |
| `resize` | `nvim_ui_try_resize` |
| `client_info` | その `attributes` で `nvim_set_client_info` を送り直す。`ChanInfo` が起きる |
| `focus` | `nvim_ui_set_focus`。`true` で `FocusGained` が起きる |
| `release` | 溜めた返事を送る |
| `write` | `[files]` と同じ形で、ファイルを書き直すか、消す |
| `wait` | Lua の式が真を返すまで、50 ms ごとに聞く。10 秒で失敗する。`curl` を待つのに使う |
| `requests` | テストのサーバーが、その数の要求を受けるまで待つ。10 秒で失敗する |
| `serve` | `stall` で止めた返事を送る。その後の要求には、すぐに返事をする |

最低限、次のシナリオを含める。

| シナリオ | 確かめること | 要件 |
|---|---|---|
| `file` | 144 DPI の 560 × 336 の PNG を開く。行 0 の下に 40 × 12 で置かれる。バッファは空の行 1 つで、変えられず、`:w` は E382 で失敗する | R2.1, R2.3 |
| `upper` | 大文字の拡張子 `B.PNG` も開く | R2.1 |
| `missing` | ないファイルと、PNG でないファイルを開く。何も置かれない。読めないファイルでは、行 0 に GUI の `error` が書かれる | R2.1 |
| `zip` | zip.vim で開いた zip の中の PNG は、名前が `/` で始まらないので、画像のファイルのバッファにしない。zip.vim が読み、load はしない | R2.1 |
| `wide` | 窓より広い画像は、窓の文字の幅で置かれる。'number' を入れ、窓の幅を変えると、C と R が変わる | R2.3, R3.2 |
| `signcolumn` | 'signcolumn' が `auto` の窓で、sign を置くと、同じ `flush` から C が減る | R3.2 |
| `cellsize` | `client_info` でセルの大きさを変えると、置き直される。`cell_size` は、`ImagePreviewChanged` の中でも後でも、新しい大きさを返す。ほかのチャンネルの `ChanInfo` と、読めない値では、置き直さず、`cell_size` も変わらない | R3.1, R6.1 |
| `split` | 同じ画像のファイルを、幅の違う 2 つの窓に出す。各窓に、その窓の幅の C で置かれる。load は 1 回である。窓を閉じると、残った窓の幅で置き直される | R2.3, R4.1 |
| `hold` | API で持った画像は、返事の前はセルがなく、`loaded` は真、`lines` は nil である。返事の後に置かれる。幅 0 の `lines` は nil である。読み込み中の画像を手放すと、返事を待たずに unload され、`loaded` は偽になる | R2.4, R4.2, R6.1 |
| `change` | ファイルを書き換えて `FocusGained` を送る。返事までは古い `id` のセルが残り、返事の後で新しい `id` で置き直され、古い `id` が unload される。ファイルを消すと、セルが消えて unload される | R4.3 |
| `ids` | API で 2 つの画像を持ち、手放し、また持つ。`id` は 0 から順に配られ、unload した `id` はすぐには配られない | R4.1, R4.2 |
| `release` | 画像のファイルを `:e` で開き直すと、新しい `id` で読む。隠れた画像のファイルのバッファは、画像を持ち続ける。API の使い手が同じ画像を持っても、読み直さない。画像のファイルのバッファを消しても、使い手が持つ間は unload されず、使い手が手放すと unload される | R4.1, R4.2 |
| `src` | `hold` は、絶対パスを受け取る。相対パスの `a.png` と `./a.png`、`data:` の `src` は error になり、load も要求もしない。`api` は 1 である | R6.1 |
| `event` | 使い手は、User autocmd `ImagePreviewChanged` で置き直す。`data.src` は `hold` の `src` である。ファイルを書き換えると、返事までは古い `id` のセルが残り、返事の後に知らせてから、古い `id` を unload する。セルの大きさを変えたときと、ファイルを消したときも知らせる。ファイルを消した後、`loaded` は偽である | R2.4, R3.1, R4.3, R6.1 |
| `error` | API で持った画像を GUI が読めないと、`error` は GUI の `error` を返す。返事の前は nil である。ファイルを PNG に書き換えて `FocusGained` を送ると、返事までは前の理由のままで、返事の後は nil になる | R6.1 |
| `url` | API で持った HTTP の URL の画像が、キャッシュのディレクトリに保存され、置かれる。404 の URL には置かない。手放してからまた持つと、取れた URL は取り直さず、取れなかった URL はもう一度取る | R5.1 |
| `recover` | 読めなかった画像のファイルを PNG に書き換え、`FocusGained` を送る。行 0 が空に戻り、画像が置かれる | R2.1, R4.3 |
| `failed` | API で持った画像のファイルを GUI が読めなかった後に、そのファイルを開く。load し直さず、行 0 に GUI の `error` が書かれる | R2.1 |
| `curl` | HOME の `.curlrc` が足す URL を、`curl` は取らない。`[1-2]` を含む URL は、広げずに 1 回だけ取り、置く | R5.1 |
| `queue` | 6 つの URL の画像を、サーバーが返事を止めた状態で持つ。要求は、先に持った 4 つの URL だけである。返事を送ると、残りの 2 つを取り、6 つとも置く。同時の要求は 4 つまでである | R5.1 |
| `cancel` | `queue` と同じ 6 つの URL を持ち、4 つを取っている間に手放す。動いていた `curl` は止まる。返事を送っても、何も保存されず、一時ファイルも残らない。また持つと、6 つとも取り直して置く。同時の要求は 4 つまでである | R5.1 |
| `colorscheme` | `:colorscheme blue` の後と、`:hi clear` の後の `ColorScheme` でも、画像のセルは印を持つ | R3.4 |
| `height` | 背の高い画像の窓を `:split` すると、各窓の高さで置かれる。`:only`、'winbar'、'cmdheight' でも置き直される。load は 1 回である | R2.3, R3.2 |
| `tui` | `attributes = {}` なら、何もしない。画像のファイルは、nvim がそのまま読む。`api` は nil である | R1.2 |
| `version` | `neovim_gui_image` が `"2"` なら、何もしない。`api` は nil である | R1.2 |
| `nocell` | セルの大きさが `"0"` か、ないなら、何もしない。`api` は nil である | R1.2 |
| `nsset` | `before` で `vim.api.nvim__ns_set` を消すと、何もしない。`api` は nil である | R1.2 |

2026-12-07 に、`python3 tests/run.py` で、27 個のシナリオがすべて通った。nvim 0.12.7 と curl 8.7.1 で、1 回である。

### 手動で確認すること

neovim-gui で、init.lua から `setup` を呼ぶ。neovim-gui の `docs/testing.md` の、画像の項目を確かめる。そのほかに、次を確かめる。

| 操作 | 期待する結果 | 要件 |
|---|---|---|
| `setup` を呼ばない init.lua で、画像のファイルを開く | nvim がファイルをそのまま読む | R1.1 |
| PNG、JPEG、GIF、HEIC、WebP、TIFF、AVIF のファイルを、1 つずつ開く | どれも描かれる | R5.2 |

## 決めていないこと

- 保存した URL の画像のファイルを、いつ消すか。
- `setup` の後に attach した GUI を見るか。
- URL の取得に失敗した理由を、API で使い手に渡すか。今は、`error` は nil で、`loaded` は偽である。
