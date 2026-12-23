const CACHE_NAME = "mt-sim-5af962bbc33bddca";
const PRECACHE_URLS = [
  "./",
  "apple-touch-icon.png",
  "chunks/abap-V4BEGBBA.js",
  "chunks/apex-MQ5HNJWG.js",
  "chunks/azcli-YPUKNCT6.js",
  "chunks/bat-DXCZQHQY.js",
  "chunks/bicep-72L32CDL.js",
  "chunks/cameligo-33NXKP5V.js",
  "chunks/chunk-2KTUCGUV.js",
  "chunks/chunk-56IKJKZH.js",
  "chunks/chunk-AKN4FFIY.js",
  "chunks/chunk-FB5IOQ5D.js",
  "chunks/chunk-QWKP4YZE.js",
  "chunks/chunk-W6T53SGF.js",
  "chunks/chunk-X7KJBBYY.js",
  "chunks/chunk-XB3RWKKO.js",
  "chunks/clojure-ET23FAMS.js",
  "chunks/coffee-O7QO3F5P.js",
  "chunks/cpp-AZAHPX26.js",
  "chunks/csharp-FGMI3LZV.js",
  "chunks/csp-AQIIHF4S.js",
  "chunks/css-UCFJS7KV.js",
  "chunks/cssMode-MW35OVHG.css",
  "chunks/cssMode-O76XBLCC.js",
  "chunks/cypher-EEV37NTK.js",
  "chunks/dart-VP7PK5DK.js",
  "chunks/dockerfile-ZNIEYG5X.js",
  "chunks/ecl-7ACHJ4RG.js",
  "chunks/elixir-JZQCDA7J.js",
  "chunks/flow9-LEM2TNDF.js",
  "chunks/freemarker2-JW5OOGJD.css",
  "chunks/freemarker2-URLHTG6S.js",
  "chunks/fsharp-MUUTLL2H.js",
  "chunks/go-2SK2NMOA.js",
  "chunks/graphql-QRYNOC2E.js",
  "chunks/handlebars-RD7R26WF.js",
  "chunks/handlebars-VCJ36K3S.css",
  "chunks/hcl-WANPNL2E.js",
  "chunks/html-764NMEYW.js",
  "chunks/html-J673NZQA.css",
  "chunks/htmlMode-JAKFOB7K.js",
  "chunks/htmlMode-PZUY25V4.css",
  "chunks/ini-4GC4IKBO.js",
  "chunks/java-25D6735V.js",
  "chunks/javascript-6WPKAOM7.css",
  "chunks/javascript-OWWDIYTO.js",
  "chunks/jsonMode-4UOQXASA.js",
  "chunks/jsonMode-ZWG33U2X.css",
  "chunks/julia-QLN3HM2S.js",
  "chunks/kotlin-4F5L7E7I.js",
  "chunks/less-OCV3WXFE.js",
  "chunks/lexon-R4E5V4OZ.js",
  "chunks/liquid-LDCN563G.css",
  "chunks/liquid-QWWPY7WM.js",
  "chunks/lua-AIOMOO5E.js",
  "chunks/m3-DLHDOSZZ.js",
  "chunks/markdown-3S5GLFOD.js",
  "chunks/mdx-7TN3WPJ5.js",
  "chunks/mdx-TTKTZQCY.css",
  "chunks/mips-DIFOKBZR.js",
  "chunks/msdax-647ENJPK.js",
  "chunks/mysql-HNPPL7ZW.js",
  "chunks/objective-c-HIYQXJKB.js",
  "chunks/pascal-QOQQVCPJ.js",
  "chunks/pascaligo-J24JVAMC.js",
  "chunks/perl-U6DBJYGK.js",
  "chunks/pgsql-2SSJ2JDL.js",
  "chunks/php-EMILRKP3.js",
  "chunks/pla-NS2OIAXY.js",
  "chunks/postiats-4WBDXDBL.js",
  "chunks/powerquery-AE2NOVE7.js",
  "chunks/powershell-RPMQYEJR.js",
  "chunks/protobuf-D7HO2DG7.js",
  "chunks/pug-RE2CGN3L.js",
  "chunks/python-IAQYDX5L.js",
  "chunks/python-R3XWJEIG.css",
  "chunks/qsharp-FJIDWJLR.js",
  "chunks/r-DGBQPFTX.js",
  "chunks/razor-EP2YXDEU.js",
  "chunks/razor-XRDPYLQK.css",
  "chunks/redis-BZNOVBIB.js",
  "chunks/redshift-LXRYT42E.js",
  "chunks/restructuredtext-P3DUT7ZU.js",
  "chunks/ruby-BL3GWB6P.js",
  "chunks/rust-7RD6EILH.js",
  "chunks/sb-AZ3BZYKC.js",
  "chunks/scala-XGEUXTE5.js",
  "chunks/scheme-Q7UKPPRA.js",
  "chunks/scss-MABQIZHB.js",
  "chunks/shell-TZ2QSRVR.js",
  "chunks/solidity-WV6XYRHA.js",
  "chunks/sophia-5D2OGVVA.js",
  "chunks/sparql-JUA2ANSF.js",
  "chunks/sql-GKH5V4IO.js",
  "chunks/st-2JQAU62I.js",
  "chunks/swift-QZAUQTZN.js",
  "chunks/systemverilog-L3NMXF6Y.js",
  "chunks/tcl-OEAE2274.js",
  "chunks/tsMode-C5BBC3A3.js",
  "chunks/tsMode-H3HUTIQH.css",
  "chunks/twig-FB3MKPSH.js",
  "chunks/typescript-57TJCPZY.css",
  "chunks/typescript-SNT733DA.js",
  "chunks/typespec-RB3RAFXR.js",
  "chunks/vb-5YQ2AFRN.js",
  "chunks/videoRecorder-YTMRGEUM.js",
  "chunks/vs-F5JPYUPV.js",
  "chunks/vs-GCGEJNC6.css",
  "chunks/wgsl-IWK4SOIV.js",
  "chunks/xml-EPP35PJF.css",
  "chunks/xml-JOL3ZR4B.js",
  "chunks/yaml-H3OSK4Z4.css",
  "chunks/yaml-HYIQ4347.js",
  "codicon-HWILWMUP.ttf",
  "diagnostics/environment_check.lua",
  "diagnostics/shadow_overlap_compare.lua",
  "favicon-16x16.png",
  "favicon-192x192.png",
  "favicon-32x32.png",
  "favicon-48x48.png",
  "favicon-96x96.png",
  "favicon.ico",
  "fonts/Inter-OFL.txt",
  "fonts/Inter-Variable.ttf",
  "fonts/NotoSansJP-OFL.txt",
  "fonts/NotoSansJP-Subset.ttf",
  "glue.wasm",
  "hb/harfbuzz.js",
  "hb/harfbuzz.wasm",
  "hb/index.mjs",
  "icon.png",
  "index.html",
  "licenses/Apache-2.0.txt",
  "licenses/MPL-2.0.txt",
  "lua_api_for_ai.md",
  "manifest.json",
  "monaco-editor.worker-IVTSVSNN.js",
  "pathkit.wasm",
  "prelude-c0a46723a288.lua",
  "prelude_drawing_path-0f1b7931cb4a.lua",
  "sample-catalog.json",
  "social-preview.jpg",
  "style-00bee200bbaa.css",
  "third-party-notices.md",
  "tutorial/inspector_scripting_standard.webp",
  "tutorial/resolve_effect_library_presets.webp",
  "web-main-3IIMZMWV.js",
  "web-main-JNAQUSE3.css"
];
const DEVELOPMENT = false;
const BUILD_ID = "aebe9b1e1623e4d2";
const CACHE_PREFIX = "mt-sim-";
const kPrecacheBatchSize = 8;
const kFixedNameContent = [
  "sample-catalog.json",
  "lua_api_for_ai.md",
  "third-party-notices.md",
];

async function precacheApplication() {
  const cache = await caches.open(CACHE_NAME);
  for (let index = 0; index < PRECACHE_URLS.length; index += kPrecacheBatchSize) {
    const batch = PRECACHE_URLS.slice(index, index + kPrecacheBatchSize);
    await Promise.all(batch.map(async (url) => {
      const request = new Request(new URL(url, self.registration.scope), { cache: "reload" });
      const response = await fetch(request);
      if (!response.ok) {
        throw new Error(`failed to precache ${url}: ${response.status}`);
      }
      await cache.put(request, response);
    }));
  }
}

self.addEventListener("install", (event) => {
  event.waitUntil(precacheApplication());
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches.keys().then((cacheNames) => {
      return Promise.all(
        cacheNames
          .filter((cacheName) => cacheName.startsWith(CACHE_PREFIX) && cacheName !== CACHE_NAME)
          .map((cacheName) => caches.delete(cacheName))
      );
    }).then(() => self.clients.claim())
  );
});

self.addEventListener("message", (event) => {
  if (event.data?.type === "SKIP_WAITING") {
    self.skipWaiting();
  } else if (event.data?.type === "GET_BUILD_ID") {
    event.ports[0]?.postMessage({ buildId: BUILD_ID });
  }
});

self.addEventListener("fetch", (event) => {
  if (event.request.method !== "GET") {
    return;
  }

  if (DEVELOPMENT) {
    return;
  }

  const url = new URL(event.request.url);

  // Serve HTML / document requests with Network-First strategy to ensure latest app frame
  if (event.request.mode === "navigate" || (event.request.headers.get("accept") || "").includes("text/html")) {
    event.respondWith(
      fetch(new Request(event.request, { cache: "no-cache" }))
        .then(async (response) => {
          if (response.ok) {
            const copy = response.clone();
            const cache = await caches.open(CACHE_NAME);
            await cache.put(new URL("index.html", self.registration.scope), copy);
          }
          return response;
        })
        .catch(() => {
          return caches.match(event.request).then((cachedResponse) =>
            cachedResponse || caches.match(new URL("index.html", self.registration.scope))
          );
        })
    );
    return;
  }

  if (url.origin !== self.location.origin || url.pathname.endsWith("/sw.js")) {
    return;
  }

  // Content files the app fetches by a fixed name. Unlike the hashed bundles,
  // their URL does not change when their contents do, so serving them
  // cache-first would pin them to whichever build first populated the cache --
  // leaving, say, the sample browser on an older set of samples than the build
  // it is running. They follow the document strategy instead: network when
  // reachable, cache only as an offline fallback.
  if (kFixedNameContent.some((name) => url.pathname.endsWith(`/${name}`))) {
    event.respondWith(
      fetch(new Request(event.request, { cache: "no-cache" }))
        .then(async (response) => {
          if (response.ok) {
            const copy = response.clone();
            const cache = await caches.open(CACHE_NAME);
            await cache.put(event.request, copy);
          }
          return response;
        })
        .catch(() => caches.match(event.request))
    );
    return;
  }

  // Cache-First strategy for static assets (JS chunks, CSS, fonts, images)
  event.respondWith(
    caches.match(event.request).then((cachedResponse) => {
      if (cachedResponse) {
        return cachedResponse;
      }
      return fetch(event.request).then(async (networkResponse) => {
        if (networkResponse && networkResponse.status === 200 && networkResponse.type === "basic") {
          const responseToCache = networkResponse.clone();
          const cache = await caches.open(CACHE_NAME);
          await cache.put(event.request, responseToCache);
        }
        return networkResponse;
      });
    })
  );
});
