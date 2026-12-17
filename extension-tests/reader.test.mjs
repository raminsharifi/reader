import assert from "node:assert/strict";
import {test} from "node:test";
import {fileURLToPath} from "node:url";
import {chromium} from "playwright";
import {Narrator} from "../extension/speech.mjs";
import "../extension/reader-text.js";

const extension = fileURLToPath(new URL("../extension", import.meta.url));
const html = `<!doctype html><html lang="en"><title>The colour of sound</title>
  <body><nav>Skip navigation</nav><main><article>
  <h1>Listening closely</h1><p>The sound of <b>rain</b>. Clouds pass overhead.</p>
  <div aria-hidden="true">Hidden</div><aside>Ads</aside><input value="Secret">
  <p id="again">Clouds pass overhead.</p><div>Silence returns.</div>
  <footer>Share</footer></article></main></body></html>`;

function wav() {
  const data = Buffer.alloc(44 + 16000 * 2 * 4);
  data.write("RIFF"); data.writeUInt32LE(data.length - 8, 4);
  data.write("WAVEfmt ", 8); data.writeUInt32LE(16, 16);
  data.writeUInt16LE(1, 20); data.writeUInt16LE(1, 22);
  data.writeUInt32LE(16000, 24); data.writeUInt32LE(32000, 28);
  data.writeUInt16LE(2, 32); data.writeUInt16LE(16, 34);
  data.write("data", 36); data.writeUInt32LE(data.length - 44, 40);
  return data;
}

test("Unicode offsets survive long unbroken words and repeated sentences", () => {
  const text = "  A storm. A storm. " + "🌿".repeat(330);
  const parts = [...phononSentences(text, "bad-locale!")];
  assert.deepEqual(parts.slice(0,2).map(s => s.text), ["A storm.", "A storm."]);
  for (const part of parts) {
    assert.ok(part.text.length <= 320 && part.text.isWellFormed());
    assert.equal(text.slice(part.start, part.end), part.text);
  }
});

test("a cancelled synthesis cannot play or advance a later read", async () => {
  const tasks = [];
  const errors = [];
  const narrator = new Narrator(() => {}, e => errors.push(e), (profile, text, lang, signal) =>
    new Promise(resolve => tasks.push({resolve, signal, text, profile})));
  narrator.load(["One.", "Two."], 0, {model:"first"}, "en", 1);
  narrator.toggle();
  assert.equal(narrator.phase, "paused");
  narrator.toggle();
  assert.equal(tasks.length, 1);
  narrator.seek(1);
  assert.ok(tasks[0].signal.aborted);
  narrator.setProfile({model:"second"});
  assert.ok(tasks[1].signal.aborted);
  assert.equal(tasks[2].text, "Two.");
  assert.equal(tasks[2].profile.model, "second");
  narrator.stop();
  for (const task of tasks.reverse()) {
    assert.ok(task.signal.aborted);
    task.resolve(new Blob([wav()]));
  }
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(narrator.phase, "idle");
  assert.deepEqual(errors, []);
});

async function fixture(t, live = false) {
  const context = await chromium.launchPersistentContext("", {
    channel:"chromium", headless:true, viewport:{width:340,height:700},
    args:["--mute-audio","--load-extension=" + extension,"--disable-extensions-except=" + extension]
  });
  t.after(() => context.close());
  const worker = context.serviceWorkers()[0] || await context.waitForEvent("serviceworker");
  const page = context.pages()[0];
  await page.route("https://fixture.test/**", route => route.fulfill({contentType:"text/html", body:html}));
  await page.goto("https://fixture.test/article");
  const calls = [];
  if (!live) {
    await context.route(/^http:\/\/127\.0\.0\.1:876[56]\//, async route => {
      const req = route.request();
      const {pathname,search} = new URL(req.url());
      if (pathname === "/api/voices") return route.fulfill({json:{models:[
        {id:"gradium/phonon-31m-en", voices:["Easton","Alba"]}, {id:"reader/other",voices:["default"]}
      ]}});
      if (pathname === "/v1/models") return route.fulfill({json:{data:[
        {id:"asr",task:"asr"}, {id:"pocket",task:"tts",mode:"offline"}, {id:"studio",task:"tts",mode:"offline"}
      ]}});
      if (pathname === "/v1/audio/voices") return route.fulfill({json:{voices:search === "?model=studio" ? ["Anna"] : ["Alba"]}});
      if (pathname === "/api/analyze-page") return route.fulfill({json:{
        chunks:[{index:0,text:"Two lines. One image."}], screenshot_ocr_text:"One image."
      }});
      calls.push({pathname,body:req.postDataJSON()});
      return route.fulfill({body:wav(),contentType:"audio/wav"});
    });
  }
  // Mount the real extension page in a background tab so the fixture stays active.
  const next = context.waitForEvent("page");
  await worker.evaluate(url => chrome.tabs.create({active:false,url}), new URL("sidepanel.html", worker.url()).href);
  const panel = await next;
  const errors = [];
  panel.on("pageerror", e => errors.push(e.message));
  t.after(() => assert.deepEqual(errors, []));
  panel.setDefaultTimeout(live ? 40000 : 6500);
  const wait = (selector, text) => panel.waitForFunction(([s,v]) => document.querySelector(s)?.textContent === v,[selector,text]);
  await wait("#domain","fixture.test");
  const highlight = () => worker.evaluate(async () => {
    const [tab] = await chrome.tabs.query({active:true, lastFocusedWindow:true});
    const [value] = await chrome.scripting.executeScript({
      target:{tabId:tab.id}, func:() => {
        const range = CSS.highlights.get("phonon-current-sentence")?.values().next().value;
        return range && [range.toString().trim(),range.startContainer.parentElement.id];
      }
    });
    return value.result;
  });
  return {page,panel,wait,highlight,calls};
}

test("tab follows exact ranges, skips noise and resumes after closing the queue", async t => {
  const {panel, wait, highlight, calls, page} = await fixture(t);
  assert.equal(calls.length, 0);
  await panel.click("#read");
  await wait("#status","Reading");
  assert.deepEqual(await panel.locator("#queue button").allTextContents(), [
    "Listening closely","The sound of rain.","Clouds pass overhead.","Clouds pass overhead.","Silence returns."
  ]);
  await panel.click("#next-btn");
  await wait("#status","Reading");
  assert.equal((await highlight())[0], "The sound of rain.");
  await panel.click("#queue button[data-index='3']");
  await wait("#status","Reading");
  await panel.click("#toggle");
  await wait("#status","Paused");
  assert.deepEqual(await highlight(), ["Clouds pass overhead.", "again"]);
  await panel.selectOption("#speed","1.5");
  await panel.click("#stop");
  await panel.click("#read");
  await wait("#status","Reading");
  assert.equal(await panel.innerText("#position"),"4 / 5");
  assert.equal(await panel.innerText("#rate"),"1.5×");
  assert.ok(calls.every(c => c.body.model === "gradium/phonon-31m-en" && c.body.voice === "Easton"));
  await page.goto("https://fixture.test/next");
  await panel.waitForSelector("#ready:visible");
});

test("compact player preserves controls and reaches 100% only when narration finishes", async t => {
  const {panel, wait, highlight} = await fixture(t);
  await panel.setViewportSize({width:260,height:500});
  await panel.emulateMedia({reducedMotion:"reduce"});
  await panel.click("#read");
  await wait("#status","Reading");
  await wait("#percent","0%");
  await panel.click("#compact-player");
  assert.equal(await panel.getAttribute("#compact-player","aria-expanded"),"false");
  assert.equal(await panel.locator("#seek").isVisible(),false);
  assert.equal(await panel.locator("#toggle").isVisible(),true);
  assert.equal(await panel.locator("#stop").isVisible(),true);
  await panel.click("#next-btn");
  await wait("#position","2 / 5");
  await wait("#status","Reading");
  await wait("#percent","20%");
  assert.equal((await highlight())[0],"The sound of rain.");

  await panel.reload();
  await panel.click("#read");
  await wait("#status","Reading");
  assert.equal(await panel.getAttribute("#compact-player","aria-expanded"),"false");
  await panel.click("#compact-player");
  assert.equal(await panel.getAttribute("#compact-player","aria-expanded"),"true");
  assert.equal(await panel.locator("#seek").isVisible(),true);
  await panel.click("#queue button[data-index='4']");
  await wait("#percent","80%");
  await wait("#status","Finished");
  await wait("#percent","100%");
});

test("selection, pick, Firecrawl and a chosen audio.cpp model with persisted voice", async t => {
  const {panel,page,wait,calls} = await fixture(t);
  await panel.click("#profile");
  await panel.selectOption("#provider","cpp");
  await panel.fill("#endpoint","http://127.0.0.1:8766/");
  await panel.click("#connect");
  await panel.selectOption("#model","studio");
  assert.deepEqual(await panel.locator("#model option").allTextContents(), ["pocket","studio"]);
  await panel.selectOption("#voice","Anna");
  await panel.click("#apply");
  assert.equal(calls.length,0);
  await panel.reload();
  await wait("#voice-name","Anna");
  await page.evaluate(() => window.getSelection().selectAllChildren(document.querySelector("#again")));
  await panel.click("#selection");
  await wait("#status","Reading");
  assert.deepEqual(calls[0],{pathname:"/v1/audio/speech",body:{
    model:"studio", input:"Clouds pass overhead.", voice:"Anna", response_format:"wav"
  }});
  await panel.click("#stop");
  await panel.click("#pick-start");
  await page.waitForSelector("#br-picker-badge",{state:"attached"});
  await page.click("#again");
  await wait("#status","Reading");
  assert.deepEqual(await panel.locator("#queue button").allTextContents(),["Clouds pass overhead.","Silence returns."]);
  await panel.click("#tools");
  await panel.click("summary");
  await panel.click("#scan");
  await wait("#status","Reading");
  assert.deepEqual(await panel.locator("#queue button").allTextContents(),["Two lines.","One image."]);
});

test("empty selections, early pause and closing the panel leave the page untouched", async t => {
  const {panel, page, wait, calls} = await fixture(t);
  await panel.click("#selection");
  await wait("#notice span","Select text on the page first.");
  assert.equal(calls.length, 0);
  let release;
  const held = new Promise(resolve => { release = resolve; });
  await panel.route("**/api/tts", async route => {
    await held;
    await route.fulfill({body:wav(),contentType:"audio/wav"});
  });
  await panel.click("#read");
  await wait("#status","Preparing…");
  await panel.click("#toggle");
  release();
  await wait("#status","Paused");
  await panel.click("#toggle");
  await wait("#status","Reading");
  await panel.click("#stop");
  await panel.click("#pick-start");
  await page.waitForSelector(".br-picker-active");
  await panel.close();
  await page.waitForSelector(".br-picker-active", {state:"detached", timeout:3000});
  assert.equal(await page.locator("article p").count(), 2);
});

test("on-device mode excludes network voices and needs no HTTP synthesis", async t => {
  const {panel,wait,calls} = await fixture(t);
  // Headless Chromium has no native voice service.
  await panel.evaluate(() => {
    const service = window.speechSynthesis;
    service.getVoices = () => [
      {name:"Remote", localService:false, voiceURI:"remote", lang:"en"},
      {name:"Local", localService:true, voiceURI:"local", lang:"en"}
    ];
    window.SpeechSynthesisUtterance = class { constructor(text) { this.text = text; } };
    service.speak = utterance => {
      window.lastSpeech = [utterance.text, utterance.voice.voiceURI, utterance.rate];
      utterance.onstart();
    };
  });
  await panel.click("#profile");
  await panel.selectOption("#provider","system");
  assert.deepEqual(await panel.locator("#voice option").allTextContents(), ["Local · en"]);
  await panel.click("#apply");
  await panel.selectOption("#speed","1.25");
  await panel.click("#read");
  await wait("#status","Reading");
  assert.deepEqual(await panel.evaluate(() => window.lastSpeech), ["Listening closely","local",1.25]);
  assert.deepEqual(calls, []);
});

test("live offline Phonon and cached VITS speech", {skip: !process.env.PHONON_LIVE}, async t => {
  const {panel,wait} = await fixture(t, true);
  await panel.click("#read");
  await wait("#status","Reading");
  await panel.click("#settings");
  await panel.selectOption("#model","facebook/mms-tts-eng");
  await panel.click("#apply");
  await wait("#model-name","facebook/mms-tts-eng");
  await wait("#status","Reading");
  await wait("#status","Finished");
  assert.equal(await panel.innerText("#position"), "5 / 5");
});

test("cached Caramel 2 voices play the selection offline", {skip: !process.env.PHONON_CARAMEL_LIVE}, async t => {
  const {panel,page,wait} = await fixture(t, true);
  await panel.click("#profile");
  await panel.selectOption("#model","naklecha/caramel-2");
  assert.match(await panel.innerText("#model-details"), /48 kHz/);
  await panel.waitForSelector('#voice option[value="caramel-2-male"]', {state:"attached"});
  assert.deepEqual(await panel.locator("#voice option").allTextContents(), ["caramel-2-female","caramel-2-male"]);
  await panel.selectOption("#voice","caramel-2-male");
  await panel.click("#apply");
  await wait("#voice-name","caramel-2-male");
  await wait("#model-name","Caramel-2");
  await page.evaluate(() => window.getSelection().selectAllChildren(document.querySelector("#again")));
  await panel.click("#selection");
  await wait("#status","Reading");
  await wait("#status","Finished");
});
