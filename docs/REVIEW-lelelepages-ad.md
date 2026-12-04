# 审核结果：LelelePages 投放申请（advertisement1）

> 审核方：了了了清理器（Lelele Cleaner）
> 日期：2026-12-04
> 申请材料：`/Users/david/Documents/GitHub/applicationtoleleleling/lelele-pages/advertisement1`

## 结论：有条件通过 · 仅方案 C（站点页脚一行）

已上线：`cleaner.leleleling.site` 页脚新增一行链接，带 `?ref=lelele-cleaner`。
**App 内不加**。理由是产品形态：清理器是原生 macOS App，用户在这里是来清磁盘的，
「发布网页」和当前任务无关；把入口塞进窗口只会变成干扰，也违背申请方自己写的「不打扰」原则。
站点页脚是全站最不打扰的位置，且和「做东西的人」这个受众重合。

## 实测（不是看文档，是实际请求）

| 项目 | 结果 |
|---|---|
| `https://pages.leleleling.site` | 200 |
| `/more.html` | 200 |
| `/assets/img/logo.png` | 200 |
| 托管 | GitHub Pages（申请书里写的是 Surge CDN，实际响应头 `server: GitHub.com`，表述与事实不符，建议他们改） |

## 发现的问题（不构成否决，但已按条件处理）

1. **「不含外部请求」不成立**：方案 A/B/D 都写了 `<img src="https://pages.leleleling.site/assets/img/logo.png">`，
   这是自动发起的跨站请求，会带 Referer，能被他们服务器统计到。审核清单 B1/B3 的说法与代码不一致。
   → 我们只采用方案 C（纯文字链接，点击才跳转），并且加 `referrerpolicy="no-referrer"`。
2. **方案 A 的无障碍问题**：关闭按钮是 `<span role="button" tabindex="0">` 塞在 `<a>` 里，只监听 `click`，
   键盘 Enter 会触发外层链接跳转而不是关闭。建议他们补 `keydown`，或把关闭按钮挪到 `<a>` 外。
3. **方案 D 的配色硬编码** `#2563eb` 和 `opacity:.72`，在深色模式和自研主题里会冲突，不建议直接复制。
4. **z-index 9998** 与多数产品的浮层接近，容易撞；我们本来也不用悬浮方案。

## 我们实际加的代码

```html
<div><a href="https://pages.leleleling.site?ref=lelele-cleaner"
        target="_blank" rel="noopener noreferrer" referrerpolicy="no-referrer"
        style="color:inherit;opacity:.62;text-decoration:none">想把作品发到网上？试试 LelelePages →</a></div>
```

- 无图、无脚本、无 iframe、无自动请求；不点等于不存在。
- 英文界面下有对应文案（`adPages`）。
- 撤销：删掉页脚里注释之间的内容即可，无残留。

## 如果他们问「能不能再大一点」

优先级顺序：页脚一行 → 首页正文不动 → App 内不加。
理由不是「不帮忙」，是清理器的用户在任务态，任何额外入口都在抢注意力；
同工作室的互推应该放在用户「完成了、想分享」的时刻，而不是「正在删缓存」的时刻。
