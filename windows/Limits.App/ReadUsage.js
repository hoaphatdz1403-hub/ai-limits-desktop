// Evaluated only in an isolated WebView2 profile at the service chosen by its owner.
// The host receives usage data. Cookies and web credentials stay inside the page.
async function readUsage(id, expectedOrigin) {
    const origin = location.origin;
    if (origin !== expectedOrigin) return { failure: "login" };
    const request = async (url, options) => {
        const response = await fetch(url, {
            credentials: "include", redirect: "error", cache: "no-store",
            signal: AbortSignal.timeout(15000), ...options
        });
        if (!response.ok) throw new Error([401, 403].includes(response.status) ? "login" :
            response.status === 429 ? "rate" : "unavailable");
        return response;
    };
    const body = async response => {
        const text = await response.text();
        if (text.length > 4000000) throw new Error("format");
        return JSON.parse(text);
    };
    try {
        if (id === "chatgpt" && origin === "https://chatgpt.com") {
            const session = await body(await request(origin + "/api/auth/session"));
            if (!session.accessToken) return { failure: "login" };
            const headers = { Authorization: "Bearer " + session.accessToken };
            if (session.account?.id) headers["ChatGPT-Account-Id"] = session.account.id;
            const usage = await body(await request(origin + "/backend-api/wham/usage", { headers }));
            return { usage };
        }

        if (id === "muse" && origin === "https://muse.ai") {
            const files = new Set([...document.scripts].map(s => s.src)
                .filter(u => u.startsWith(origin + "/_next/static/") && u.includes(".js")));
            for (const file of [...files].slice(0, 100)) {
                const js = await (await request(file)).text();
                const action = js.match(/"([0-9a-f]{40,})",[^"]{0,200}"fetchSubscriptionAction"/)?.[1];
                if (!action) continue;
                const rows = await (await request(origin + "/", { method: "POST", headers: {
                    Accept: "text/x-component", "Next-Action": action, "Content-Type": "text/plain;charset=UTF-8"
                }, body: JSON.stringify([{includeAgreement: true}]) })).text();
                for (const line of rows.split("\n")) {
                    try {
                        const row = JSON.parse(line.slice(line.indexOf(":") + 1));
                        if (row?.success && row.subscription?.usage?.percentUsed != null)
                            return { usage: { subscription: row.subscription } };
                    } catch { /* unrelated streaming row */ }
                }
                break;
            }
            return { failure: "format" };
        }

        const coding = id === "alibaba-coding-plan";
        let gateway, site, china = false;
        if (origin === "https://home.qwencloud.com" && id === "qwen-token-plan") {
            gateway = "https://cs-data.qwencloud.com";
            site = "QWENCLOUD";
        } else if ((coding || id === "alibaba-token-plan") && origin === "https://modelstudio.console.alibabacloud.com") {
            gateway = "https://bailian-singapore-cs.alibabacloud.com";
            site = coding ? "MODELSTUDIO_ALIBABACLOUD" : "MODELSTUDIO_ALBABACLOUD";
        } else if ((coding || id === "alibaba-token-plan") && origin === "https://bailian.console.aliyun.com") {
            china = true;
            gateway = "https://bailian-cs.console.aliyun.com";
            site = "BAILIAN_ALIYUN";
        } else return { failure: "login" };

        const about = await body(await request(origin + "/tool/user/info.json"));
        if (!about.data?.secToken) return { failure: "login" };
        const action = china ? "BroadScopeAspnGateway" : "IntlBroadScopeAspnGateway";
        const api = coding ? "zeldaEasy.broadscope-bailian.codingPlan.queryCodingPlanInstanceInfoV2" :
            "zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/usage";
        const data = { cornerstoneParam: { feTraceId: crypto.randomUUID(), feURL: origin, protocol: "V2",
            console: "ONE_CONSOLE", productCode: "p_efm", domain: location.hostname, consoleSite: site } };
        if (coding) data.queryCodingPlanInstanceInfoRequest = {
            commodityCode: china ? "sfm_codingplan_public_cn" : "sfm_codingplan_public_intl", onlyLatestOne: true
        };
        const form = new URLSearchParams({product: "sfm_bailian", action, region: china ? "cn-beijing" : "ap-southeast-1",
            language: "en-US", sec_token: about.data.secToken, params: JSON.stringify({ Api: api, V: "1.0", Data: data }) });
        const usage = await body(await request(gateway + "/data/api.json?action=" + action + "&product=sfm_bailian&api=" + api + "&_v=undefined",
            { method: "POST", body: form, headers: { Accept: "application/json" } }));
        return { usage };
    } catch (error) {
        return { failure: ["login", "rate"].includes(error.message) ? error.message : "unavailable" };
    }
}
