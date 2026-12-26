import { test } from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import { readFile } from 'node:fs/promises';

const js = await readFile(new URL('../Limits.App/ReadUsage.js', import.meta.url), 'utf8');
function page(origin, respond, scripts = []) {
    const calls = [];
    const read = vm.runInNewContext(js + '\nreadUsage', {
        location: new URL(origin), URLSearchParams, AbortSignal, crypto,
        document: { scripts: scripts.map(src => ({src})) },
        fetch: async (url, options) => {
            calls.push([url, options]);
            assert.equal(options.redirect, 'error');
            assert.equal(options.credentials, 'include');
            const reply = respond(url, options);
            return reply instanceof Response ? reply : new Response(typeof reply === 'string' ? reply : JSON.stringify(reply));
        }
    });
    return { calls, read: (id, expected = origin) => read(id, expected) };
}
test('wrong origin never starts requests', async () => {
    const p = page('https://example.com', () => { throw Error(); });
    assert.equal((await p.read('chatgpt', 'https://chatgpt.com')).failure, 'login');
    assert.equal((await p.read('chatgpt')).failure, 'login');
    assert.equal(p.calls.length, 0);
});
test('ChatGPT uses the current site only and returns no session object', async () => {
    const p = page('https://chatgpt.com', (url, options) => {
        if (url === 'https://chatgpt.com/api/auth/session') return {accessToken:'synthetic', account:{id:'demo'}};
        assert.equal(url, 'https://chatgpt.com/backend-api/wham/usage');
        assert.equal(options.headers.Authorization, 'Bearer synthetic');
        assert.equal(options.headers['ChatGPT-Account-Id'], 'demo');
        return {rate_limit:{primary_window:{used_percent:11}}};
    });
    const result = await p.read('chatgpt');
    assert.equal(result.usage.rate_limit.primary_window.used_percent, 11);
    assert.ok(!JSON.stringify(result).includes('synthetic'));
});
test('no credentials, rate limits and error redaction', async () => {
    for (const [status, failure] of [[401,'login'],[403,'login'],[429,'rate'],[500,'unavailable']]) {
        const p = page('https://chatgpt.com', () => new Response('private', {status}));
        const result = await p.read('chatgpt');
        assert.equal(result.failure, failure);
        assert.ok(!JSON.stringify(result).includes('private'));
    }
    assert.equal((await page('https://chatgpt.com', () => ({})).read('chatgpt')).failure, 'login');
});
test('Muse ignores third-party scripts and irrelevant rows', async () => {
    const p = page('https://muse.ai', url => {
        if (url.endsWith('.js')) return '"' + 'a'.repeat(44) + '",null,"fetchSubscriptionAction"';
        return '0:invalid\n1:{"success":true}\n2:{"success":true,"subscription":{"usage":{"percentUsed":15}}}';
    }, ['https://example.org/other.js','https://muse.ai/_next/static/chunks/demo.js']);
    assert.equal((await p.read('muse')).usage.subscription.usage.percentUsed, 15);
    assert.equal(p.calls.length, 2);
});
for (const [host, gateway, service] of [
    ['home.qwencloud.com','cs-data.qwencloud.com','qwen-token-plan'],
    ['bailian.console.aliyun.com','bailian-cs.console.aliyun.com','alibaba-token-plan'],
    ['modelstudio.console.alibabacloud.com','bailian-singapore-cs.alibabacloud.com','alibaba-coding-plan']
]) {
    test('restricted console gateway for ' + host, async () => {
        const p = page('https://' + host, (url, options) => {
            if (url.endsWith('/tool/user/info.json')) return {data:{secToken:'mock'}};
            assert.equal(new URL(url).host, gateway);
            assert.equal(options.body.get('sec_token'), 'mock');
            const params = JSON.parse(options.body.get('params'));
            assert.equal(params.Data.cornerstoneParam.domain, host);
            assert.equal(!!params.Data.queryCodingPlanInstanceInfoRequest, service.includes('coding'));
            return {per1WeekPercentage:0.6};
        });
        const result = await p.read(service);
        assert.equal(result.usage.per1WeekPercentage, 0.6);
        assert.ok(!JSON.stringify(result).includes('mock'));
    });
}
