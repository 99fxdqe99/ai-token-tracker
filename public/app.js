(() => {
  const state = {
    range: "all",
    source: "all",
    q: "",
    data: null,
    pricing: null,
    importedRecords: []
  };

  const PALETTE = ["#0a84ff", "#30d158", "#bf5af2", "#5ac8fa", "#ff9f0a", "#ff375f", "#64d2ff", "#98989d"];

  const $ = (id) => document.getElementById(id);
  const toArray = (v) => (Array.isArray(v) ? v : v ? [v] : []);

  function fmtNum(n) {
    const v = Number(n || 0);
    if (v >= 1e9) return (v / 1e9).toFixed(2) + "B";
    if (v >= 1e6) return (v / 1e6).toFixed(2) + "M";
    if (v >= 1e3) return (v / 1e3).toFixed(1) + "K";
    return v.toLocaleString("zh-CN");
  }

  function fmtExact(n) {
    return Number(n || 0).toLocaleString("zh-CN");
  }

  function escapeHtml(s) {
    return String(s == null ? "" : s)
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function showToast(msg) {
    const t = $("toast");
    t.textContent = msg;
    t.classList.remove("hidden");
    clearTimeout(showToast._timer);
    showToast._timer = setTimeout(() => t.classList.add("hidden"), 2600);
  }

  async function fetchStats(forceRefresh = false) {
    const params = new URLSearchParams({
      range: state.range,
      source: state.source,
      q: state.q
    });
    if (forceRefresh) params.set("refresh", "1");
    const res = await fetch("/api/stats?" + params.toString());
    if (!res.ok) throw new Error("获取统计数据失败");
    state.data = await res.json();
    renderAll();
  }

  function renderAll() {
    const d = state.data;
    if (!d) return;
    const s = d.summary || {};
    const rate = Number(d.usd_to_cny || 7.25);

    $("lastUpdated").textContent = `最近扫描：${d.generated_at || "-"} · 汇率 1 USD = ¥${rate}`;
    $("kpiTotalTokens").textContent = fmtNum(s.total_tokens);
    $("kpiTokenSplit").textContent = `输入 ${fmtNum(s.input_tokens)} · 输出 ${fmtNum(s.output_tokens)} · 缓存 ${fmtNum((s.cache_read || 0) + (s.cache_write || 0))}`;
    $("kpiTotalCost").textContent = `¥${Number(s.cost_cny || 0).toFixed(2)}`;
    $("kpiTotalUsd").textContent = `$${Number(s.cost_usd || 0).toFixed(4)} USD`;
    $("kpiTodayTokens").textContent = fmtNum(s.today_tokens);
    $("kpiTodayCost").textContent = `今日预估 ¥${Number(s.today_cny || 0).toFixed(2)} ($${Number(s.today_usd || 0).toFixed(4)})`;
    $("kpiRecordCount").textContent = `${fmtExact(s.record_count)} 条`;
    $("kpiCoverage").textContent = `${s.source_count || 0} 个来源 · ${s.model_count || 0} 个模型`;

    renderQuotaAndSubs(d.quota || {}, toArray(d.subscriptions), toArray(d.live_quotas));
    renderSources(toArray(d.sources_status));
    syncSourceSelect(toArray(d.by_source), toArray(d.sources_status));
    renderDailyChart(toArray(d.by_date));
    renderSourceChart(toArray(d.by_source), rate);
    renderModelBars(toArray(d.by_model), rate);
    renderTable(toArray(d.records), rate);
  }

  function renderQuotaAndSubs(q, subs, liveQuotas = []) {
    const quotaEl = $("quotaBars");
    const liveHtml = liveQuotas.map((lq) => {
      const pct = Number(lq.pct || 0);
      const cls = pct >= 90 ? "quota-fill-danger" : pct >= 65 ? "quota-fill-warn" : "quota-fill-ok";
      const barW = Math.min(100, Math.max(pct > 0 ? 2 : 0, pct));
      return `
        <div class="bar-row">
          <div class="bar-meta">
            <span><span class="badge badge-ok" style="margin-right:6px;">官方实时</span>${escapeHtml(lq.label)}</span>
            <span class="hint">${escapeHtml(lq.detail || "")}</span>
          </div>
          <div class="bar-track">
            <div class="bar-fill ${cls}" style="width:${barW.toFixed(1)}%"></div>
          </div>
        </div>
      `;
    }).join("");

    const items = [
      {
        label: "今日费用额度",
        used: `¥${Number(q.today_cny || 0).toFixed(2)}`,
        limit: `¥${Number(q.daily_budget_cny || 50).toFixed(0)}`,
        pct: Number(q.daily_cost_pct || 0)
      },
      {
        label: "今日 Token 额度",
        used: fmtNum(q.today_tokens || 0),
        limit: fmtNum(q.daily_token_limit || 20000000),
        pct: Number(q.daily_token_pct || 0)
      },
      {
        label: `本周费用额度 (${q.week_start || "本周"} 起)`,
        used: `¥${Number(q.week_cny || 0).toFixed(2)}`,
        limit: `¥${Number(q.weekly_budget_cny || 300).toFixed(0)}`,
        pct: Number(q.weekly_cost_pct || 0)
      },
      {
        label: "本周 Token 额度",
        used: fmtNum(q.week_tokens || 0),
        limit: fmtNum(q.weekly_token_limit || 100000000),
        pct: Number(q.weekly_token_pct || 0)
      }
    ];
    const budgetHtml = items.map((it) => {
      const cls = it.pct >= 90 ? "quota-fill-danger" : it.pct >= 65 ? "quota-fill-warn" : "quota-fill-ok";
      const barW = Math.min(100, Math.max(it.pct > 0 ? 2 : 0, it.pct));
      return `
        <div class="bar-row">
          <div class="bar-meta">
            <span>${escapeHtml(it.label)}</span>
            <span><strong>${it.used}</strong> / ${it.limit} <span class="hint">(${it.pct.toFixed(1)}%)</span></span>
          </div>
          <div class="bar-track">
            <div class="bar-fill ${cls}" style="width:${barW.toFixed(1)}%"></div>
          </div>
        </div>
      `;
    }).join("");
    quotaEl.innerHTML = liveHtml + budgetHtml;

    $("subsSummaryHint").textContent = `${q.active_sub_count || 0} 个有效会员 · 折合月费 ¥${Number(q.monthly_sub_cny || 0).toFixed(2)}`;
    const subsEl = $("subsList");
    if (!subs.length) {
      subsEl.innerHTML = '<div class="empty-state">暂未配置会员信息，点击顶部「👑 会员与额度」添加</div>';
      return;
    }
    subsEl.innerHTML = subs.map((s) => {
      const active = s.status === "active";
      const autoTag = s.auto_detected ? '<span class="badge badge-ok" style="margin-left:6px;">自动读取</span>' : "";
      return `
        <div class="sub-card">
          <div class="sub-card-top">
            <span>${escapeHtml(s.platform)}${autoTag}</span>
            <span class="badge ${active ? "badge-ok" : "badge-empty"}">${active ? "使用中" : "已停用"}</span>
          </div>
          <div class="sub-plan">${escapeHtml(s.plan)} · ¥${Number(s.price_cny || 0).toFixed(0)}/${escapeHtml(s.billing_cycle || "月付")}</div>
          <div class="sub-meta">日额度：${escapeHtml(s.daily_quota || "-")} | 周额度：${escapeHtml(s.weekly_quota || "-")}</div>
          <div class="sub-meta">续费/到期：${escapeHtml(s.renew_date || "-")}</div>
        </div>
      `;
    }).join("");
  }

  function renderSources(list) {
    const grid = $("sourcesGrid");
    grid.innerHTML = list.map((item) => {
      const badgeClass = item.status === "ok" && item.records > 0
        ? "badge-ok"
        : item.status === "error"
          ? "badge-err"
          : "badge-empty";
      const badgeText = item.status === "ok"
        ? (item.records > 0 ? `${item.records} 条` : "已检测")
        : item.status === "error" ? "读取受限" : "未安装";
      return `
        <div class="source-pill" title="${escapeHtml(item.path || "")}">
          <div class="source-pill-top">
            <span>${escapeHtml(item.name)}</span>
            <span class="badge ${badgeClass}">${badgeText}</span>
          </div>
          <div class="source-pill-detail">${escapeHtml(item.detail || "")}</div>
        </div>
      `;
    }).join("");
  }

  function syncSourceSelect(bySource, statusList) {
    const sel = $("sourceSelect");
    const current = state.source;
    const names = new Set();
    bySource.forEach((x) => x.source && names.add(x.source));
    statusList.forEach((x) => {
      if (x.records > 0 && x.name !== "手动录入 / 账单导入") names.add(x.name);
    });
    if (current !== "all") names.add(current);
    const opts = ['<option value="all">全部 AI 来源</option>'];
    Array.from(names).sort().forEach((n) => {
      opts.push(`<option value="${escapeHtml(n)}">${escapeHtml(n)}</option>`);
    });
    sel.innerHTML = opts.join("");
    sel.value = current;
  }

  function setupHiDPICanvas(canvas) {
    const dpr = window.devicePixelRatio || 1;
    const rect = canvas.parentElement.getBoundingClientRect();
    const w = Math.max(200, Math.floor(rect.width));
    const h = Math.max(180, Math.floor(rect.height));
    canvas.width = w * dpr;
    canvas.height = h * dpr;
    canvas.style.width = w + "px";
    canvas.style.height = h + "px";
    const ctx = canvas.getContext("2d");
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    return { ctx, w, h };
  }

  function renderDailyChart(daily) {
    const canvas = $("dailyChart");
    const { ctx, w, h } = setupHiDPICanvas(canvas);
    ctx.clearRect(0, 0, w, h);

    const isLight = document.documentElement.getAttribute("data-theme") === "light";
    const mutedColor = isLight ? "#64748b" : "#94a3b8";
    const gridColor = isLight ? "rgba(15,23,42,0.08)" : "rgba(148,163,184,0.14)";

    if (!daily.length) {
      ctx.fillStyle = mutedColor;
      ctx.font = "13px Segoe UI, sans-serif";
      ctx.textAlign = "center";
      ctx.fillText("暂无该筛选条件下的消耗数据，可点击右上角「+ 记一笔 / 导入账单」", w / 2, h / 2);
      return;
    }

    const slice = daily.slice(-30);
    const pad = { top: 18, right: 16, bottom: 34, left: 56 };
    const plotW = w - pad.left - pad.right;
    const plotH = h - pad.top - pad.bottom;
    const maxVal = Math.max(...slice.map((d) => Number(d.total_tokens || 0)), 1);

    // Horizontal grid
    ctx.font = "11px Segoe UI, sans-serif";
    ctx.fillStyle = mutedColor;
    ctx.strokeStyle = gridColor;
    ctx.lineWidth = 1;
    for (let i = 0; i <= 4; i++) {
      const y = pad.top + (plotH * i) / 4;
      const val = maxVal * (1 - i / 4);
      ctx.beginPath();
      ctx.moveTo(pad.left, y);
      ctx.lineTo(w - pad.right, y);
      ctx.stroke();
      ctx.textAlign = "right";
      ctx.fillText(fmtNum(val), pad.left - 8, y + 4);
    }

    const slotW = plotW / slice.length;
    const barW = Math.max(6, Math.min(34, slotW * 0.62));
    const step = Math.max(1, Math.ceil(slice.length / 8));

    slice.forEach((d, i) => {
      const x = pad.left + i * slotW + (slotW - barW) / 2;
      const inH = (Number(d.input_tokens || 0) / maxVal) * plotH;
      const outH = (Number(d.output_tokens || 0) / maxVal) * plotH;
      const cacheH = (Number(d.cache_tokens || 0) / maxVal) * plotH;

      let curY = pad.top + plotH;
      if (inH > 0) {
        const gIn = ctx.createLinearGradient(0, curY - inH, 0, curY);
        gIn.addColorStop(0, "#5ac8fa");
        gIn.addColorStop(1, "#0a84ff");
        ctx.fillStyle = gIn;
        ctx.fillRect(x, curY - inH, barW, inH);
        curY -= inH;
      }
      if (outH > 0) {
        const gOut = ctx.createLinearGradient(0, curY - outH, 0, curY);
        gOut.addColorStop(0, "#6ee7b7");
        gOut.addColorStop(1, "#30d158");
        ctx.fillStyle = gOut;
        ctx.fillRect(x, curY - outH, barW, outH);
        curY -= outH;
      }
      if (cacheH > 0) {
        const gCache = ctx.createLinearGradient(0, curY - cacheH, 0, curY);
        gCache.addColorStop(0, "#d8b4fe");
        gCache.addColorStop(1, "#bf5af2");
        ctx.fillStyle = gCache;
        ctx.fillRect(x, curY - cacheH, barW, cacheH);
      }

      if (i % step === 0 || i === slice.length - 1) {
        ctx.fillStyle = mutedColor;
        ctx.textAlign = "center";
        const label = String(d.date || "").slice(5);
        ctx.fillText(label, x + barW / 2, h - 12);
      }
    });
  }

  function renderSourceChart(bySource, rate) {
    const canvas = $("sourceChart");
    const { ctx, w, h } = setupHiDPICanvas(canvas);
    ctx.clearRect(0, 0, w, h);

    const legendEl = $("sourceLegend");
    const total = bySource.reduce((acc, x) => acc + Number(x.total_tokens || 0), 0);
    const isLight = document.documentElement.getAttribute("data-theme") === "light";
    const textColor = isLight ? "#0f172a" : "#eef2ff";
    const mutedColor = isLight ? "#64748b" : "#94a3b8";

    if (!bySource.length || total <= 0) {
      ctx.fillStyle = mutedColor;
      ctx.font = "13px Segoe UI, sans-serif";
      ctx.textAlign = "center";
      ctx.fillText("暂无数据", w / 2, h / 2);
      legendEl.innerHTML = '<div class="hint">暂无来源统计数据</div>';
      return;
    }

    const cx = w / 2;
    const cy = h / 2;
    const radius = Math.min(w, h) * 0.42;
    const inner = radius * 0.62;
    let startAngle = -Math.PI / 2;

    bySource.forEach((item, idx) => {
      const ratio = Number(item.total_tokens || 0) / total;
      const sweep = ratio * Math.PI * 2;
      ctx.beginPath();
      ctx.moveTo(cx, cy);
      ctx.arc(cx, cy, radius, startAngle, startAngle + sweep);
      ctx.closePath();
      ctx.fillStyle = PALETTE[idx % PALETTE.length];
      ctx.fill();
      startAngle += sweep;
    });

    // Donut hole
    ctx.beginPath();
    ctx.arc(cx, cy, inner, 0, Math.PI * 2);
    ctx.fillStyle = isLight ? "#f4f7fc" : "#0c111e";
    ctx.fill();
    ctx.strokeStyle = isLight ? "rgba(15,23,42,0.08)" : "rgba(255,255,255,0.12)";
    ctx.lineWidth = 1.5;
    ctx.stroke();

    ctx.fillStyle = textColor;
    ctx.font = "700 18px Segoe UI, sans-serif";
    ctx.textAlign = "center";
    ctx.fillText(fmtNum(total), cx, cy + 2);
    ctx.fillStyle = mutedColor;
    ctx.font = "11px Segoe UI, sans-serif";
    ctx.fillText("总 Tokens", cx, cy + 20);

    legendEl.innerHTML = bySource.map((item, idx) => {
      const pct = ((Number(item.total_tokens || 0) / total) * 100).toFixed(1);
      const cny = (Number(item.cost_usd || 0) * rate).toFixed(2);
      return `
        <div class="legend-item">
          <div class="legend-left">
            <span class="legend-swatch" style="background:${PALETTE[idx % PALETTE.length]}"></span>
            <span>${escapeHtml(item.source)}</span>
          </div>
          <div class="legend-val">${fmtNum(item.total_tokens)} (${pct}%) · ¥${cny}</div>
        </div>
      `;
    }).join("");
  }

  function renderModelBars(byModel, rate) {
    const el = $("modelBars");
    if (!byModel.length) {
      el.innerHTML = '<div class="empty-state">暂无模型消耗记录</div>';
      return;
    }
    const maxVal = Math.max(...byModel.map((m) => Number(m.total_tokens || 0)), 1);
    el.innerHTML = byModel.slice(0, 15).map((m) => {
      const pct = Math.max(2, (Number(m.total_tokens || 0) / maxVal) * 100);
      const cny = (Number(m.cost_usd || 0) * rate).toFixed(2);
      return `
        <div class="bar-row">
          <div class="bar-meta">
            <span><strong>${escapeHtml(m.model)}</strong> <span class="hint">(${m.count} 次)</span></span>
            <span>${fmtNum(m.total_tokens)} tokens · <strong>¥${cny}</strong> <span class="hint">($${Number(m.cost_usd || 0).toFixed(4)})</span></span>
          </div>
          <div class="bar-track">
            <div class="bar-fill" style="width:${pct.toFixed(1)}%"></div>
          </div>
        </div>
      `;
    }).join("");
  }

  function renderTable(records, rate) {
    const tbody = $("recordsBody");
    $("tableCountHint").textContent = `当前显示 ${records.length} 条`;
    if (!records.length) {
      tbody.innerHTML = '<tr><td colspan="10" class="empty-state">暂无匹配的消耗记录</td></tr>';
      return;
    }
    tbody.innerHTML = records.map((r) => {
      const cacheTotal = Number(r.cache_read || 0) + Number(r.cache_write || 0);
      const cny = (Number(r.cost_usd || 0) * rate).toFixed(3);
      const projNote = [r.project, r.note].filter(Boolean).join(" · ") || "-";
      const action = r.is_manual
        ? `<button class="btn-del" data-del="${escapeHtml(r.id)}">删除</button>`
        : '<span class="hint">自动扫描</span>';
      return `
        <tr>
          <td>${escapeHtml(r.timestamp)}</td>
          <td>${escapeHtml(r.source)}</td>
          <td><code>${escapeHtml(r.model)}</code></td>
          <td title="${escapeHtml(projNote)}">${escapeHtml(projNote.slice(0, 28))}</td>
          <td class="num">${fmtExact(r.input_tokens)}</td>
          <td class="num">${fmtExact(r.output_tokens)}</td>
          <td class="num">${fmtExact(cacheTotal)}</td>
          <td class="num"><strong>${fmtExact(r.total_tokens)}</strong></td>
          <td class="num">¥${cny}</td>
          <td>${action}</td>
        </tr>
      `;
    }).join("");
  }

  function exportCsv() {
    if (!state.data) return;
    const records = toArray(state.data.records);
    const rate = Number(state.data.usd_to_cny || 7.25);
    const header = ["timestamp", "source", "model", "project", "note", "input_tokens", "output_tokens", "cache_read", "cache_write", "total_tokens", "cost_usd", "cost_cny"];
    const lines = [header.join(",")];
    records.forEach((r) => {
      const row = [
        r.timestamp, r.source, r.model, r.project || "", r.note || "",
        r.input_tokens, r.output_tokens, r.cache_read, r.cache_write,
        r.total_tokens, r.cost_usd, (Number(r.cost_usd || 0) * rate).toFixed(4)
      ].map((v) => '"' + String(v == null ? "" : v).replace(/"/g, '""') + '"');
      lines.push(row.join(","));
    });
    const blob = new Blob(["\uFEFF" + lines.join("\n")], { type: "text/csv;charset=utf-8;" });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url;
    a.download = `ai-token-report-${new Date().toISOString().slice(0, 10)}.csv`;
    a.click();
    URL.revokeObjectURL(url);
    showToast("已导出 CSV 报告");
  }

  function parseCsv(text) {
    const lines = text.replace(/^\uFEFF/, "").split(/\r?\n/).filter((l) => l.trim());
    if (lines.length < 2) return [];
    const headers = lines[0].split(",").map((h) => h.trim().replace(/^"|"$/g, "").toLowerCase());
    const out = [];
    for (let i = 1; i < lines.length; i++) {
      const cols = lines[i].split(",").map((c) => c.trim().replace(/^"|"$/g, ""));
      const obj = {};
      headers.forEach((h, idx) => { obj[h] = cols[idx] || ""; });
      const inTok = Number(obj.input_tokens || obj.prompt_tokens || obj.input || 0);
      const outTok = Number(obj.output_tokens || obj.completion_tokens || obj.output || 0);
      const cRead = Number(obj.cache_read || obj.cache_read_input_tokens || 0);
      const cWrite = Number(obj.cache_write || obj.cache_creation_input_tokens || 0);
      if (inTok + outTok + cRead + cWrite <= 0) continue;
      out.push({
        source: obj.source || obj.provider || "账单导入",
        model: obj.model || "gpt-4o",
        timestamp: obj.timestamp || obj.date || obj.time || new Date().toISOString(),
        input_tokens: inTok,
        output_tokens: outTok,
        cache_read: cRead,
        cache_write: cWrite,
        project: obj.project || "",
        note: obj.note || "CSV 导入"
      });
    }
    return out;
  }

  async function openPricingModal() {
    const res = await fetch("/api/pricing");
    state.pricing = await res.json();
    $("usdToCnyInput").value = state.pricing.usd_to_cny || 7.25;
    renderPricingRows();
    $("pricingModal").classList.remove("hidden");
  }

  function renderPricingRows() {
    const models = toArray(state.pricing.models);
    $("pricingBody").innerHTML = models.map((m, idx) => `
      <tr data-idx="${idx}">
        <td><input type="text" data-field="pattern" value="${escapeHtml(m.pattern)}" style="text-align:left;width:130px;" /></td>
        <td><input type="text" data-field="name" value="${escapeHtml(m.name)}" style="text-align:left;width:140px;" /></td>
        <td class="num"><input type="number" step="0.01" data-field="input" value="${m.input}" /></td>
        <td class="num"><input type="number" step="0.01" data-field="output" value="${m.output}" /></td>
        <td class="num"><input type="number" step="0.01" data-field="cache_read" value="${m.cache_read}" /></td>
        <td class="num"><input type="number" step="0.01" data-field="cache_write" value="${m.cache_write}" /></td>
      </tr>
    `).join("");
  }

  async function openSubsModal() {
    const res = await fetch("/api/subscriptions");
    state.subsConfig = await res.json();
    $("dailyBudgetInput").value = state.subsConfig.daily_budget_cny ?? 50;
    $("weeklyBudgetInput").value = state.subsConfig.weekly_budget_cny ?? 300;
    $("dailyTokenInput").value = state.subsConfig.daily_token_limit ?? 20000000;
    $("weeklyTokenInput").value = state.subsConfig.weekly_token_limit ?? 100000000;
    state.subsConfig.subscriptions = toArray(state.subsConfig.subscriptions);
    renderSubsEditRows();
    $("subsModal").classList.remove("hidden");
  }

  function renderSubsEditRows() {
    const list = state.subsConfig.subscriptions || [];
    $("subsEditBody").innerHTML = list.map((s, idx) => `
      <tr data-sidx="${idx}">
        <td><input type="text" data-sfield="platform" value="${escapeHtml(s.platform)}" /></td>
        <td><input type="text" data-sfield="plan" value="${escapeHtml(s.plan)}" /></td>
        <td>
          <select data-sfield="billing_cycle">
            <option value="月付" ${s.billing_cycle === "月付" ? "selected" : ""}>月付</option>
            <option value="年付" ${s.billing_cycle === "年付" ? "selected" : ""}>年付</option>
            <option value="按量" ${s.billing_cycle === "按量" ? "selected" : ""}>按量</option>
            <option value="免费" ${s.billing_cycle === "免费" ? "selected" : ""}>免费</option>
          </select>
        </td>
        <td><input type="number" step="1" data-sfield="price_cny" value="${Number(s.price_cny || 0)}" style="text-align:right;" /></td>
        <td><input type="text" data-sfield="daily_quota" value="${escapeHtml(s.daily_quota || "")}" /></td>
        <td><input type="text" data-sfield="weekly_quota" value="${escapeHtml(s.weekly_quota || "")}" /></td>
        <td><input type="text" data-sfield="renew_date" value="${escapeHtml(s.renew_date || "")}" /></td>
        <td>
          <select data-sfield="status">
            <option value="active" ${s.status === "active" ? "selected" : ""}>使用中</option>
            <option value="inactive" ${s.status !== "active" ? "selected" : ""}>已停用</option>
          </select>
        </td>
        <td><button type="button" class="btn-del" data-del-sub="${idx}">删</button></td>
      </tr>
    `).join("");
  }

  async function loadBriefing(dateStr) {
    $("briefingContent").textContent = "正在生成每日消耗简报...";
    const q = dateStr ? ("?date=" + encodeURIComponent(dateStr)) : "";
    const res = await fetch("/api/briefing" + q);
    const data = await res.json();
    state.currentBriefing = data;
    $("briefingDate").value = data.date;
    $("briefingContent").textContent = data.markdown || "";
  }

  function bindEvents() {
    $("rangeFilter").addEventListener("click", (e) => {
      const btn = e.target.closest(".seg-btn");
      if (!btn) return;
      document.querySelectorAll(".seg-btn").forEach((b) => b.classList.remove("active"));
      btn.classList.add("active");
      state.range = btn.dataset.range;
      fetchStats();
    });

    $("sourceSelect").addEventListener("change", (e) => {
      state.source = e.target.value;
      fetchStats();
    });

    let searchTimer = null;
    $("searchInput").addEventListener("input", (e) => {
      state.q = e.target.value.trim();
      clearTimeout(searchTimer);
      searchTimer = setTimeout(fetchStats, 220);
    });

    $("btnRescan").addEventListener("click", async () => {
      showToast("正在重新扫描本地 AI 工具日志...");
      await fetchStats(true);
      showToast("扫描完成");
    });

    $("btnExportCsv").addEventListener("click", exportCsv);
    $("btnPricing").addEventListener("click", openPricingModal);
    $("btnSubs").addEventListener("click", openSubsModal);
    $("btnEditQuota").addEventListener("click", openSubsModal);
    $("btnBriefing").addEventListener("click", () => {
      $("briefingModal").classList.remove("hidden");
      loadBriefing($("briefingDate").value || "");
    });
    $("btnLoadBriefing").addEventListener("click", () => loadBriefing($("briefingDate").value));
    $("btnCopyBriefing").addEventListener("click", async () => {
      if (!state.currentBriefing) return;
      try {
        await navigator.clipboard.writeText(state.currentBriefing.markdown);
        showToast("已复制 Markdown 每日简报到剪贴板");
      } catch {
        showToast("复制失败，请手动选中文本复制");
      }
    });
    $("btnSaveBriefing").addEventListener("click", async () => {
      const dt = $("briefingDate").value || "";
      const res = await fetch("/api/briefing/save", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ date: dt })
      });
      if (res.ok) {
        const j = await res.json();
        showToast("简报已保存至：" + j.path);
      }
    });
    $("btnAddModelRow").addEventListener("click", () => {
      if (!state.pricing) return;
      state.pricing.models = toArray(state.pricing.models);
      state.pricing.models.unshift({ pattern: "new-model", name: "自定义模型", input: 1.0, output: 4.0, cache_read: 0.1, cache_write: 1.0 });
      renderPricingRows();
    });
    $("btnAddSubRow").addEventListener("click", () => {
      if (!state.subsConfig) return;
      state.subsConfig.subscriptions.push({
        id: "sub-" + Date.now(),
        platform: "新 AI 平台",
        plan: "Plus 会员",
        billing_cycle: "月付",
        price_cny: 0,
        daily_quota: "无限制",
        weekly_quota: "无限制",
        renew_date: "2026-12-31",
        status: "active",
        note: ""
      });
      renderSubsEditRows();
    });
    $("subsEditBody").addEventListener("click", (e) => {
      const btn = e.target.closest("[data-del-sub]");
      if (!btn) return;
      state.subsConfig.subscriptions.splice(Number(btn.dataset.delSub), 1);
      renderSubsEditRows();
    });
    $("btnSaveSubs").addEventListener("click", async () => {
      const list = [];
      document.querySelectorAll("#subsEditBody tr").forEach((tr, idx) => {
        const prev = (state.subsConfig.subscriptions && state.subsConfig.subscriptions[idx]) || {};
        const item = { id: prev.id || ("sub-" + idx), note: prev.note || "" };
        tr.querySelectorAll("[data-sfield]").forEach((inp) => {
          const f = inp.dataset.sfield;
          item[f] = f === "price_cny" ? Number(inp.value || 0) : inp.value;
        });
        list.push(item);
      });
      const payload = {
        daily_budget_cny: Number($("dailyBudgetInput").value || 50),
        weekly_budget_cny: Number($("weeklyBudgetInput").value || 300),
        daily_token_limit: Number($("dailyTokenInput").value || 20000000),
        weekly_token_limit: Number($("weeklyTokenInput").value || 100000000),
        subscriptions: list
      };
      const res = await fetch("/api/subscriptions", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(payload)
      });
      if (res.ok) {
        $("subsModal").classList.add("hidden");
        showToast("会员与日/周额度设置已保存");
        await fetchStats();
      }
    });

    $("btnTheme").addEventListener("click", () => {
      const cur = document.documentElement.getAttribute("data-theme");
      const next = cur === "dark" ? "light" : "dark";
      document.documentElement.setAttribute("data-theme", next);
      $("btnTheme").textContent = next === "dark" ? "🌙" : "☀️";
      localStorage.setItem("ai-token-theme", next);
      renderAll();
    });

    const savedTheme = localStorage.getItem("ai-token-theme");
    if (savedTheme) {
      document.documentElement.setAttribute("data-theme", savedTheme);
      $("btnTheme").textContent = savedTheme === "dark" ? "🌙" : "☀️";
    }

    $("btnAddManual").addEventListener("click", () => {
      const now = new Date();
      now.setMinutes(now.getMinutes() - now.getTimezoneOffset());
      $("manualTimestamp").value = now.toISOString().slice(0, 16);
      $("manualModal").classList.remove("hidden");
    });

    document.querySelectorAll("[data-close]").forEach((btn) => {
      btn.addEventListener("click", () => $(btn.dataset.close).classList.add("hidden"));
    });

    document.querySelectorAll(".tab-btn").forEach((btn) => {
      btn.addEventListener("click", () => {
        document.querySelectorAll(".tab-btn").forEach((b) => b.classList.remove("active"));
        btn.classList.add("active");
        document.querySelectorAll(".tab-panel").forEach((p) => p.classList.add("hidden"));
        $(btn.dataset.tab).classList.remove("hidden");
      });
    });

    $("manualForm").addEventListener("submit", async (e) => {
      e.preventDefault();
      const fd = new FormData(e.target);
      const payload = {
        source: fd.get("source"),
        model: fd.get("model"),
        input_tokens: Number(fd.get("input_tokens") || 0),
        output_tokens: Number(fd.get("output_tokens") || 0),
        cache_read: Number(fd.get("cache_read") || 0),
        cache_write: Number(fd.get("cache_write") || 0),
        timestamp: fd.get("timestamp") ? String(fd.get("timestamp")).replace("T", " ") + ":00" : "",
        note: fd.get("note") || ""
      };
      const res = await fetch("/api/manual", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(payload)
      });
      if (res.ok) {
        $("manualModal").classList.add("hidden");
        showToast("已保存一条消耗记录");
        await fetchStats();
      }
    });

    $("importFile").addEventListener("change", async (e) => {
      const file = e.target.files[0];
      if (!file) return;
      const text = await file.text();
      let parsed = [];
      try {
        if (file.name.toLowerCase().endsWith(".json")) {
          const j = JSON.parse(text);
          parsed = Array.isArray(j) ? j : (j.records || j.data || []);
        } else {
          parsed = parseCsv(text);
        }
      } catch (err) {
        $("importPreview").textContent = "解析失败：" + err.message;
        $("btnConfirmImport").disabled = true;
        return;
      }
      state.importedRecords = parsed;
      $("importPreview").textContent = parsed.length
        ? `成功解析 ${parsed.length} 条记录（首条示例：${parsed[0].source} / ${parsed[0].model} / 输入 ${parsed[0].input_tokens} / 输出 ${parsed[0].output_tokens}）`
        : "未识别到有效 Token 记录，请检查文件格式";
      $("btnConfirmImport").disabled = parsed.length === 0;
    });

    $("btnConfirmImport").addEventListener("click", async () => {
      if (!state.importedRecords.length) return;
      const res = await fetch("/api/manual", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ records: state.importedRecords })
      });
      if (res.ok) {
        const result = await res.json();
        $("manualModal").classList.add("hidden");
        state.importedRecords = [];
        $("importFile").value = "";
        showToast(`成功导入 ${result.added} 条账单记录`);
        await fetchStats();
      }
    });

    $("recordsBody").addEventListener("click", async (e) => {
      const btn = e.target.closest("[data-del]");
      if (!btn) return;
      const id = btn.dataset.del;
      const res = await fetch("/api/manual/delete", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ id })
      });
      if (res.ok) {
        showToast("已删除该手动记录");
        await fetchStats();
      }
    });

    $("btnSavePricing").addEventListener("click", async () => {
      if (!state.pricing) return;
      const models = [];
      document.querySelectorAll("#pricingBody tr").forEach((tr) => {
        const m = {};
        tr.querySelectorAll("input[data-field]").forEach((inp) => {
          const f = inp.dataset.field;
          m[f] = (f === "pattern" || f === "name") ? inp.value.trim() : Number(inp.value || 0);
        });
        if (m.pattern) models.push(m);
      });
      state.pricing.usd_to_cny = Number($("usdToCnyInput").value || 7.25);
      state.pricing.models = models;
      const res = await fetch("/api/pricing", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(state.pricing)
      });
      if (res.ok) {
        $("pricingModal").classList.add("hidden");
        showToast("模型定价与汇率已保存");
        await fetchStats(true);
      }
    });

    window.addEventListener("resize", () => {
      if (state.data) {
        renderDailyChart(toArray(state.data.by_date));
        renderSourceChart(toArray(state.data.by_source), Number(state.data.usd_to_cny || 7.25));
      }
    });
  }

  bindEvents();
  fetchStats().catch((err) => {
    $("lastUpdated").textContent = "加载失败：" + err.message;
  });
})();
