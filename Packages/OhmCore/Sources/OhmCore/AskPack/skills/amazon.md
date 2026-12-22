Compare products across tabs by ASIN, real price, rating, and seller; gate checkout.

# Skill: Amazon (`amazon.com`)
- Compare with one `browser_open(urls: [...])`, then `browser_read` each tab for title, price, rating, reviews, and seller.
- Clean URLs to `/dp/<ASIN>`; drop `ref=`, `th`, `psc`, `tag`, and tracking parameters.
- Price is `.a-price .a-offscreen`; ignore struck-through list prices and check `Ships from` / `Sold by`.
- Search rows are `[data-component-type="s-search-result"]` with `data-asin`; skip `Sponsored` rows unless asked.
- Never Buy Now, Place your order, Add to Cart, or Subscribe & Save without explicit approval.
