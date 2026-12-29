const CACHE_NAME = "mt-sim-5cdb2ae9bdaa15d8";
const PRECACHE_URLS = [
  "./",
  "apple-touch-icon.png",
  "chunks/abap-NITWWC52.js",
  "chunks/apex-6ZEUFUZY.js",
  "chunks/azcli-QVGHGBCG.js",
  "chunks/bat-TVEBSBCJ.js",
  "chunks/bicep-HW2RDFCQ.js",
  "chunks/cameligo-SMJJXANV.js",
  "chunks/chunk-2FTPRJMY.js",
  "chunks/chunk-32ENHCGO.js",
  "chunks/chunk-53D5Y5KP.js",
  "chunks/chunk-EMBIDUMY.js",
  "chunks/chunk-NEBPDHDY.js",
  "chunks/chunk-O77KNO2X.js",
  "chunks/chunk-PL4FEHGS.js",
  "chunks/chunk-SQHAMHPG.js",
  "chunks/clojure-KJPMVVMD.js",
  "chunks/coffee-AZOVZEMK.js",
  "chunks/cpp-NBVPPGFI.js",
  "chunks/csharp-4LBHPEHP.js",
  "chunks/csp-BTU6T3QP.js",
  "chunks/css-H2YGKCV5.js",
  "chunks/cssMode-DZM7UMAW.js",
  "chunks/cssMode-GEZCSSOY.css",
  "chunks/cypher-FYERQPTN.js",
  "chunks/dart-E6TEA24J.js",
  "chunks/dockerfile-RUWXZSML.js",
  "chunks/ecl-6HOPIZYX.js",
  "chunks/elixir-5LDVFNUU.js",
  "chunks/flow9-5NNCT4FM.js",
  "chunks/freemarker2-4KCWAZZD.js",
  "chunks/freemarker2-VQKOIUVG.css",
  "chunks/fsharp-Y3FRYDIF.js",
  "chunks/go-EXCHV23A.js",
  "chunks/graphql-GR6G4INJ.js",
  "chunks/handlebars-JP7ICI6N.js",
  "chunks/handlebars-LKJEQOEX.css",
  "chunks/hcl-ON4SB2CY.js",
  "chunks/html-GCJSJPNW.css",
  "chunks/html-QXFJQF3Z.js",
  "chunks/htmlMode-HT3WSXDE.css",
  "chunks/htmlMode-IGPVD4LO.js",
  "chunks/ini-VSTGLEQE.js",
  "chunks/java-4KQEOGN7.js",
  "chunks/javascript-2EJLSOBD.js",
  "chunks/javascript-UJT3GYNL.css",
  "chunks/jsonMode-LTWFU3CP.css",
  "chunks/jsonMode-WAINKP7T.js",
  "chunks/julia-NAY5RIU2.js",
  "chunks/kotlin-DCJQJF4X.js",
  "chunks/less-F4IMUZXN.js",
  "chunks/lexon-4M5UZBKN.js",
  "chunks/liquid-5DZNSKOB.js",
  "chunks/liquid-UDMIPK6D.css",
  "chunks/lua-2DN5EZIV.js",
  "chunks/m3-DC7RVKI4.js",
  "chunks/markdown-6MY4QXRA.js",
  "chunks/mdx-S42MNQ2R.js",
  "chunks/mdx-T7SADLME.css",
  "chunks/mips-ZGBK32VH.js",
  "chunks/msdax-GHRUFAQ5.js",
  "chunks/mysql-4X4SOFHC.js",
  "chunks/objective-c-NUYX2PEX.js",
  "chunks/pascal-FKMPBUCV.js",
  "chunks/pascaligo-LN24JUMM.js",
  "chunks/perl-2JEKJM62.js",
  "chunks/pgsql-J5W6USW7.js",
  "chunks/php-L6TRIVTT.js",
  "chunks/pla-NZF53DPS.js",
  "chunks/postiats-TI2YQR6T.js",
  "chunks/powerquery-U2OOHJ5V.js",
  "chunks/powershell-BQ6DLVKB.js",
  "chunks/protobuf-4PEBULUS.js",
  "chunks/pug-2WNL42KB.js",
  "chunks/python-5AKY46GQ.css",
  "chunks/python-6NWGORMF.js",
  "chunks/qsharp-B5LGFQ36.js",
  "chunks/r-CUYCZRLS.js",
  "chunks/razor-L7REPPEO.js",
  "chunks/razor-W2CBHRLE.css",
  "chunks/redis-GSE3P3ZY.js",
  "chunks/redshift-T5CSAKPG.js",
  "chunks/restructuredtext-DAO7JK2S.js",
  "chunks/ruby-J3UCRRD3.js",
  "chunks/rust-OGKXYJSW.js",
  "chunks/sb-ZWQ7WGON.js",
  "chunks/scala-TKGQSLDI.js",
  "chunks/scheme-F5EJJLEE.js",
  "chunks/scss-E6WAEHRI.js",
  "chunks/shell-IV3W2ONR.js",
  "chunks/solidity-M6EUOC5B.js",
  "chunks/sophia-5QFZCPZC.js",
  "chunks/sparql-CLGL4EHT.js",
  "chunks/sql-DXCLVFN6.js",
  "chunks/st-ZRIT3KR6.js",
  "chunks/swift-2LM2CDVM.js",
  "chunks/systemverilog-NPJLK66S.js",
  "chunks/tcl-E2WVXMX6.js",
  "chunks/tsMode-3ZDPISKO.js",
  "chunks/tsMode-YM5FH4NC.css",
  "chunks/twig-3NCCSEKX.js",
  "chunks/typescript-2NFJQWXZ.css",
  "chunks/typescript-FDPLISRG.js",
  "chunks/typespec-ZE5HP6ZT.js",
  "chunks/vb-LMIOMAR3.js",
  "chunks/videoRecorder-YPHXPP5J.js",
  "chunks/vs-NUHZKBGC.js",
  "chunks/vs-SW4XENVA.css",
  "chunks/wgsl-WR6OTZKW.js",
  "chunks/xml-BUD5IET5.js",
  "chunks/xml-FLYAJTXJ.css",
  "chunks/yaml-HZYQKOHX.css",
  "chunks/yaml-ZHTVA4WJ.js",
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
  "monaco-editor.worker-KJXFNTPV.js",
  "pathkit.wasm",
  "prelude-890ab665bdaa.lua",
  "prelude_drawing_path-0f1b7931cb4a.lua",
  "sample-catalog.json",
  "social-preview.jpg",
  "style-00bee200bbaa.css",
  "third-party-notices.md",
  "tutorial/inspector_scripting_standard.webp",
  "tutorial/resolve_effect_library_presets.webp",
  "web-main-DXQZQPAI.js",
  "web-main-GD5UTJH6.css"
];
const DEVELOPMENT = false;
const BUILD_ID = "f5ffdd8e08964b61";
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
