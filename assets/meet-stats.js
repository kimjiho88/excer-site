/* ============================================================
   동네친구들 모임 집계 (활동 통계의 모임 구역과 홈의 요즘 모임이 같이 쓴다)
   ------------------------------------------------------------
   소식의 모임 글 묶음(site_posts_v 의 category 벙 소식: id, title, author, meta, attend_count)을 받아
   횟수, 참석 수, 모임장 수, 간 곳, 종류, 요일과 시간 표를 센다. 화면은 이 값을 그리기만 한다.

   지키는 선(여기 한 곳에서만 고친다):
   - 사람 이름은 내보내지 않는다. 모임장은 글쓴이의 가짓수만 센다.
   - 집이나 주소로 보이는 장소 이름(PRIVATE)은 간 곳에서 뺀다.
   - '자주 간 곳'에는 지도에서 고른 곳(좌표가 있는 글)이고 두 번 이상 간 곳만 올린다.
   - 아직 시작하지 않은 모임은 세지 않는다.

   종류와 사진은 assets/bung-photo.js(BUNGPHOTO)가 먼저 실려 있으면 그 규칙으로 고르고, 없으면 종류 없이 센다.
   recent 는 종류가 잡힌 모임을 최근 것부터 열두 건(글 번호, 날짜, 종류 이름, 사진, 참석 수). 제목과 장소는 넣지 않는다(이름이 들어 있을 수 있다).
   요일은 0(월)~6(일), 시간 구간은 대화 통계와 같은 여섯 구간(아침 6~10, 점심 11~13, 오후 14~17, 저녁 18~21, 밤 22~0, 새벽 1~5)이고 시작 시각으로 센다.
   ============================================================ */
(function () {
  "use strict";
  var PRIVATE = /(로|길)\s*\d|\d+(-\d+)?번지|\d+\s*(동|호|층)(\s|$)|^(서울|경기|인천)\s|(^|\s)집$|우리\s?집|네\s?집|님\s?집|자택|자취|숙소|아지트|주소|빌$|빌라|빌리지|아파트|오피스텔|맨션|하우스|레지던스|원룸/;
  var BANDS = [[6, 7, 8, 9, 10], [11, 12, 13], [14, 15, 16, 17], [18, 19, 20, 21], [22, 23, 0], [1, 2, 3, 4, 5]];
  var YMD = /^\d{4}-\d{2}-\d{2}$/, HM = /^\d{2}:\d{2}$/;

  /* 같은 가게를 다르게 적은 것을 묶는 열쇠: 소문자로, 띄어쓰기와 부호를 뺀다 */
  function placeKey(v) { return String(v == null ? "" : v).toLowerCase().replace(/[\s()[\]{}.,\u00B7\-_/'"!?~]+/g, ""); }
  function weekdayOf(ymd) { return (new Date(ymd + "T00:00:00Z").getUTCDay() + 6) % 7; }
  function kstNowKey() { return new Date(Date.now() + 9 * 3600000).toISOString().slice(0, 16); }   // 한국 시간 "YYYY-MM-DDTHH:MM"
  function isPrivatePlace(name) { return PRIVATE.test(String(name || "").trim()); }

  /* rows: 모임 글 배열. opt.now: 지금(한국 시간 열쇠, 시험용). 돌려주는 값에 사람 이름은 없다 */
  function compute(rows, opt) {
    var now = (opt && opt.now) || kstNowKey(), B = window.BUNGPHOTO;
    var hosts = {}, hostN = 0, places = {}, placeN = 0, kinds = {}, kindN = 0;
    var grid = [0, 1, 2, 3, 4, 5, 6].map(function () { return [0, 0, 0, 0, 0, 0]; });
    var n = 0, attend = 0, sized = 0, recent = [];
    (Array.isArray(rows) ? rows : []).forEach(function (p) {
      var m = p && p.meta && typeof p.meta === "object" ? p.meta : null;
      if (!m || !YMD.test(m.date || "")) return;
      var hm = HM.test(m.time || "") ? m.time : "";
      if (m.date + "T" + (hm || "00:00") > now) return;   // 아직 시작하지 않은 모임
      n += 1;
      var a = String(p.author || "").trim();
      if (a && !hosts[a]) { hosts[a] = 1; hostN += 1; }
      var ac = Number(p.attend_count);
      if (p.attend_count != null && ac > 0) { attend += ac; sized += 1; }
      if (hm) {
        var h = +hm.slice(0, 2);
        for (var b = 0; b < BANDS.length; b++) if (BANDS[b].indexOf(h) >= 0) { grid[weekdayOf(m.date)][b] += 1; break; }
      }
      var pl = String(m.place || "").trim(), pk = pl && !isPrivatePlace(pl) ? placeKey(pl) : "";
      if (pk) {
        var e = places[pk];
        if (!e) { e = places[pk] = { n: 0, names: {}, geo: false }; placeN += 1; }
        e.n += 1; e.names[pl] = (e.names[pl] || 0) + 1;
        if (m.lat != null && m.lng != null && isFinite(Number(m.lat)) && isFinite(Number(m.lng))) e.geo = true;
      }
      if (B) {
        var nm = "", lb = "";
        try { nm = B.name(p, m) || ""; lb = nm ? B.label(nm) || "" : ""; } catch (err) {}
        if (nm && lb) {
          var k = kinds[lb];
          if (!k) { k = kinds[lb] = { label: lb, n: 0, img: nm }; kindN += 1; }   // 사진은 그 종류의 첫 모임에 붙은 것
          k.n += 1;
          recent.push({ id: p.id, date: m.date, time: hm, label: lb, img: nm, attend: p.attend_count != null && ac > 0 ? ac : null });
        }
      }
    });
    recent.sort(function (x, y) { return (y.date + "T" + (y.time || "00:00")).localeCompare(x.date + "T" + (x.time || "00:00")) || (Number(y.id) || 0) - (Number(x.id) || 0); });
    var byN = function (x, y) { return y.n - x.n || String(x.label || x.name).localeCompare(String(y.label || y.name), "ko"); };
    var kindList = Object.keys(kinds).map(function (k) { return kinds[k]; }).sort(byN);
    var placeList = Object.keys(places).map(function (k) { return places[k]; })
      .filter(function (e) { return e.geo && e.n >= 2; })
      .map(function (e) {
        var name = Object.keys(e.names).sort(function (x, y) { return e.names[y] - e.names[x] || x.length - y.length; })[0];   // 가장 많이 적은 표기
        return { n: e.n, name: name };
      }).sort(byN);
    var gmx = 0, best = null;
    grid.forEach(function (row, w) { row.forEach(function (v, b) { if (v > gmx) { gmx = v; best = [w, b]; } }); });
    return { n: n, attend: attend, sized: sized, hosts: hostN, placeN: placeN, kindN: kindN, kinds: kindList, places: placeList, grid: grid, gmx: gmx, best: best, recent: recent.slice(0, 12) };
  }

  window.MEETSTATS = { PRIVATE: PRIVATE, isPrivatePlace: isPrivatePlace, placeKey: placeKey, weekdayOf: weekdayOf, compute: compute };
})();
