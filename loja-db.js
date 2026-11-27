// Liga a vitrine ao Supabase sem mexer no layout: a loja continua chamando
// /api/home, /api/busca, /api/variants e /api/combo, e este arquivo responde
// essas chamadas com os produtos publicados no banco. Sem configuração, ou se o
// banco falhar ou estiver vazio, a chamada falha como antes e a loja mantém os
// cards que já estão no HTML.
(function () {
  var C = window.MDSURF_SUPABASE || {};
  if (!C.url || !C.anonKey || !window.fetch) return;
  var realFetch = window.fetch.bind(window);
  var DB = window.MDSURF_DB = { list: [], byHandle: {}, colecoes: [] };

  function slug(t) {
    return String(t || '').normalize('NFD').replace(/[̀-ͯ]/g, '')
      .toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '');
  }
  function norm(t) { return slug(t).replace(/-/g, ' '); }
  function tamOrdem(a, b) {
    var x = parseFloat(String(a.option).replace(',', '.')), y = parseFloat(String(b.option).replace(',', '.'));
    return (isNaN(x) || isNaN(y)) ? String(a.option).localeCompare(String(b.option)) : x - y;
  }

  function produto(r) {
    var imgs = (r.product_images || []).slice().sort(function (a, b) {
      return (b.is_main - a.is_main) || (a.position - b.position);
    }).map(function (i) { return i.url; });
    var promo = r.promo_price_cents, preco = promo || r.price_cents;
    var p = {
      handle: r.slug, title: r.name, brand: r.brand, model: r.model || r.brand,
      color: r.color || '', category: r.category, description: r.description || '',
      specs: r.specs || '', image: imgs[0] || '', images: imgs
    };
    p.variants = (r.product_variants || []).map(function (v) {
      return { id: r.slug + '::' + v.size, option: v.size, stock: v.stock, available: v.stock > 0,
        priceCents: preco, compareCents: promo ? r.price_cents : 0 };
    }).sort(tamOrdem);
    return p;
  }

  var HDR = /^sb_/.test(C.anonKey) ? { apikey: C.anonKey }
    : { apikey: C.anonKey, Authorization: 'Bearer ' + C.anonKey };
  // Vitrines montadas no painel. Sem a tabela (vitrines.sql não rodado) ou com
  // erro, a home volta a separar por marca.
  var vitrines = realFetch(C.url + '/rest/v1/collections?published=eq.true' +
    '&select=slug,title,subtitle,destaque,sort_order,product_collections(position,products(slug))' +
    '&order=sort_order.asc,created_at.asc', { headers: HDR, cache: 'no-store' })
    .then(function (r) { return r.ok ? r.json() : []; }).catch(function () { return []; });

  var catalogo = realFetch(C.url + '/rest/v1/products?published=eq.true' +
    '&select=slug,name,brand,model,category,color,price_cents,promo_price_cents,description,specs,' +
    'product_images(url,position,is_main),product_variants(size,stock)' +
    '&order=sort_order.asc,created_at.desc',
    // Chave nova (sb_publishable_...) vai só no apikey; a antiga (JWT) vai nos dois.
    { headers: HDR, cache: 'no-store' })
    .then(function (r) { if (!r.ok) throw new Error('catalogo ' + r.status); return r.json(); });

  DB.ready = Promise.all([catalogo, vitrines]).then(function (res) {
    DB.list = res[0].map(produto);
    DB.list.forEach(function (p) { DB.byHandle[p.handle] = p; });
    DB.colecoes = (res[1] || []).map(function (c) {
      var itens = (c.product_collections || []).filter(function (x) { return x.products && DB.byHandle[x.products.slug]; })
        .sort(function (a, b) { return a.position - b.position; })
        .map(function (x) { return DB.byHandle[x.products.slug]; });
      return { handle: c.slug, title: c.title, subtitle: c.subtitle || '', destaque: !!c.destaque, products: itens };
    }).filter(function (c) { return c.products.length; });
    return DB;
  });
  DB.ready.catch(function () {});

  function grupos(chave) {
    var m = {}, out = [];
    DB.list.forEach(function (p) {
      var k = p[chave] || p.brand;
      if (!m[k]) out.push(m[k] = { title: k, handle: slug(k), items: [] });
      m[k].items.push(p);
    });
    return out.sort(function (a, b) { return b.items.length - a.items.length; });
  }

  var rotas = {
    home: function () {
      if (!DB.list.length) throw new Error('catalogo vazio');
      var marcas = grupos('brand');
      var cols = DB.colecoes, dest = cols.filter(function (c) { return c.destaque; })[0];
      if (cols.length) return {
        menu: marcas.map(function (g) { return { title: g.title, handle: g.handle, total: g.items.length }; }),
        destaque: dest ? { title: dest.title, subtitle: dest.subtitle, href: '#colecao/todos', botao: 'Ver todos',
          products: dest.products } : null,
        sections: cols.filter(function (c) { return c !== dest; }).map(function (c) {
          return { title: c.title, handle: c.handle, total: c.products.length, products: c.products };
        })
      };
      return {
        menu: marcas.map(function (g) {
          return { title: g.title, handle: g.handle, total: g.items.length,
            children: grupos.call(null, 'model').filter(function (s) {
              return s.items[0].brand === g.title && s.title !== g.title;
            }).map(function (s) { return { title: s.title, handle: s.handle, count: s.items.length }; }) };
        }),
        destaque: { title: 'Mais Vendidos', subtitle: 'Os pares que mais saem. Escolha o seu antes que acabe.',
          href: '#colecao/mais-vendidos', botao: 'Ver todos', products: DB.list.slice(0, 12) },
        sections: marcas.map(function (g) {
          return { title: g.title, handle: g.handle, total: g.items.length, products: g.items };
        })
      };
    },
    busca: function (q) {
      var t = norm(q.get('q'));
      return { products: DB.list.filter(function (p) {
        return norm([p.title, p.brand, p.model, p.color].join(' ')).indexOf(t) >= 0;
      }).slice(0, 8) };
    },
    variants: function (q) {
      var out = [];
      (q.get('ids') || '').split(',').forEach(function (id) {
        var h = id.split('::')[0], p = DB.byHandle[h];
        var v = p && p.variants.filter(function (x) { return x.id === id; })[0];
        if (v) out.push({ id: v.id, priceCents: v.priceCents, compareCents: v.compareCents,
          title: p.title, option: v.option, modelo: p.model, cor: p.color, image: p.image, handle: h });
      });
      return { variants: out };
    },
    combo: function () {
      return { modelos: grupos('model').map(function (g) {
        return { key: g.handle, title: g.title, marca: g.items[0].brand, image: g.items[0].image };
      }) };
    },
    modelo: function (q, key) {
      var g = grupos('model').filter(function (x) { return x.handle === key; })[0] || { title: '', items: [] };
      var off = +q.get('offset') || 0, lim = +q.get('limit') || 18;
      return { title: g.title, total: g.items.length,
        cores: g.items.slice(off, off + lim).map(function (p) {
          return { handle: p.handle, cor: p.color || p.title, thumb: p.image, image: p.image, variants: p.variants };
        }) };
    }
  };

  window.fetch = function (input, init) {
    var u = typeof input === 'string' ? input : (input && input.url) || '';
    var m = u.match(/^\/api\/(home|busca|variants|combo)(?:\/modelo\/([^?]+))?(?:\?(.*))?$/);
    if (!m) return realFetch(input, init);
    return DB.ready.then(function () {
      var q = new URLSearchParams(m[3] || '');
      var body = m[2] ? rotas.modelo(q, decodeURIComponent(m[2])) : rotas[m[1]](q);
      return new Response(JSON.stringify(body), { headers: { 'Content-Type': 'application/json' } });
    });
  };
})();
