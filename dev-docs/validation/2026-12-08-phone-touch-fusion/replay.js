'use strict';
// 离线概念回放：使用 DOM 命中与合成 PointerEvent，不验证原生触点捕获、pt 或系统手势。
window.runTouchConceptReplay = async function runTouchConceptReplay(w = window) {
  const d = w.document;
  const surface = d.getElementById('surface');
  const snapshot = () => w.__touchConcept.snapshot();
  const wait = ms => new Promise(resolve => w.setTimeout(resolve, ms));
  const results = [];
  const geometryResults = [];
  let nextId = 100;
  const assert = (condition, message) => { if (!condition) throw new Error(message); };
  const close = (a, b) => Math.abs(a - b) < 0.01;
  const neutral = s => [...s.left, ...s.right].every(v => v === 0) && !s.pointers && !s.actions.length;
  const reset = () => w.dispatchEvent(new w.Event('blur'));
  const click = selector => {
    const el = d.querySelector(selector);
    assert(el, '找不到 ' + selector);
    el.click();
  };
  const settleLayout = async () => {
    // 跨三个渲染帧，让尺寸重算、ResizeObserver 和滚动命中完成；不假定固定毫秒数。
    for (let i=0; i<3; i++) await new Promise(resolve => w.requestAnimationFrame(resolve));
    surface.scrollIntoView({block:'center'});
    await new Promise(resolve => w.requestAnimationFrame(resolve));
  };
  const configure = async (layout, orientation, visibility = 'quiet') => {
    if (snapshot().menu) click('#resume');
    click(`.controls [data-layout="${layout}"]`);
    click(`.controls [data-orientation="${orientation}"]`);
    click(`.controls [data-visibility="${visibility}"]`);
    await settleLayout();
  };
  const globalPoint = p => {
    const r = surface.getBoundingClientRect(), g = snapshot().geometry;
    return {x: r.left + p.x * r.width / g.width, y: r.top + p.y * r.height / g.height};
  };
  const center = el => {
    const r = el.getBoundingClientRect(), sr = surface.getBoundingClientRect(), g = snapshot().geometry;
    return {x: ((r.left + r.right) / 2 - sr.left) * g.width / sr.width,
      y: ((r.top + r.bottom) / 2 - sr.top) * g.height / sr.height};
  };
  const pointer = (type, id, p) => {
    const c = globalPoint(p);
    const target = type === 'pointerdown' ? d.elementFromPoint(c.x, c.y) : surface;
    assert(target, `视口内无 DOM 命中：${type} ${JSON.stringify(p)}`);
    target.dispatchEvent(new w.PointerEvent(type, {bubbles: true, cancelable: true,
      pointerId: id, pointerType: 'touch', isPrimary: false, button: 0,
      buttons: type === 'pointerup' || type === 'pointercancel' ? 0 : 1,
      clientX: c.x, clientY: c.y}));
  };
  const begin = p => { const id = nextId++; pointer('pointerdown', id, p); return id; };
  const end = (id, p, type = 'pointerup') => pointer(type, id, p);
  const anchors = () => {
    const g = snapshot().geometry;
    return {left: {x: g.leftAnchor[0], y: g.leftAnchor[1]}, right: {x: g.rightAnchor[0], y: g.rightAnchor[1]}};
  };
  const moved = p => ({x: p.x + 14, y: p.y - 12});
  const beginAxes = () => {
    const p = anchors(), left = begin(p.left), right = begin(p.right);
    pointer('pointermove', left, moved(p.left));
    pointer('pointermove', right, moved(p.right));
    const s = snapshot();
    assert(s.owners.left === left && s.owners.right === right, '左右轴未独立获得归属 '+JSON.stringify({owners:s.owners,pointers:s.pointers,orientation:s.orientation,layout:s.layout}));
    assert(s.left.some(v => v !== 0) && s.right.some(v => v !== 0), '左右移动未产生输入');
    return {p, left, right};
  };
  const test = async (name, fn) => {
    reset();
    try { await fn(); results.push({name, pass: true}); }
    catch (e) { results.push({name, pass: false, error: String(e.message || e)}); }
    finally { reset(); }
  };
  const common = ['A','B','X','Y','LT','LB','RT','RB','Up','Down','Left','Right','L3','R3'];
  const systems = ['View','Menu','Guide'];
  const overlap = (a, b) => Math.min(a.x + a.w, b.x + b.w) - Math.max(a.x, b.x) > 0.01 &&
    Math.min(a.y + a.h, b.y + b.h) - Math.max(a.y, b.y) > 0.01;
  const rect = el => {
    const r = el.getBoundingClientRect(), sr = surface.getBoundingClientRect(), g = snapshot().geometry;
    return {x: (r.left - sr.left) * g.width / sr.width, y: (r.top - sr.top) * g.height / sr.height,
      w: r.width * g.width / sr.width, h: r.height * g.height / sr.height};
  };
  const inRect = (p, r, epsilon = 0.02) => p.x >= r.x-epsilon && p.x <= r.x+r.w+epsilon && p.y >= r.y-epsilon && p.y <= r.y+r.h+epsilon;

  for (const layout of ['fusion', 'standard']) {
    for (const orientation of ['landscape', 'portrait']) {
      await configure(layout, orientation);
      for (const visibility of ['quiet','learn','visible']) {
        click(`.controls [data-visibility="${visibility}"]`);
        await wait(20);
        await test(`${layout}/${orientation}/${visibility} 全部游戏键常驻与几何稳定`, () => {
          const g = snapshot().geometry;
          const keys = [...d.querySelectorAll('#game-keys [data-game]')];
          assert(keys.length === 17 && [...common,...systems].every(a => keys.some(el => el.dataset.game === a)), '17 个游戏键未全部常驻');
          assert(!d.getElementById('full-toggle') && !d.getElementById('extra-panel'), '残留隐藏/展开系统层');
          const items = [...keys, d.getElementById('app-menu')].map(el => ({name:el.dataset.game || el.id,el,...rect(el)}));
          for (const item of items) {
            assert(item.w >= 43.99 && item.h >= 43.99, item.name + ' 小于 44 个设计单位');
            assert(item.x >= -0.01 && item.y >= -0.01 && item.x+item.w <= g.width+0.01 && item.y+item.h <= g.height+0.01, item.name + ' 越界');
            const c = globalPoint(center(item.el));
            assert(d.elementFromPoint(c.x,c.y) === item.el, item.name + ' 中心被其他 DOM 截获');
          }
          for (let i=0; i<items.length; i++) for (let j=i+1; j<items.length; j++) assert(!overlap(items[i],items[j]),items[i].name+' 与 '+items[j].name+' 重叠');
          for(const action of systems) {
            const k=g.keys.find(k=>k.action===action);
            assert(k.x>g.width/2 && k.y<g.height/3,action+' 不在右上角');
          }
          geometryResults.push({layout,orientation,visibility,gameKeys:keys.length,commonKeys:common.length,systemKeys:systems.length,minDesignHit:44,overlaps:0,
            leftAnchor:g.leftAnchor,rightAnchor:g.rightAnchor,shoulders:g.keys.filter(k=>['LT','LB','RT','RB'].includes(k.action)),surfaceScale:surface.getBoundingClientRect().width/g.width});
        });
      }
      click('.controls [data-visibility="quiet"]');
      for (const action of [...common, ...systems]) {
        for (const buttonFirst of [true,false]) {
          await test(`${layout}/${orientation}/${action}/${buttonFirst?'按键先落':'区域先落'} 独立组合与局部释放`, () => {
            const el = d.querySelector(`[data-game="${action}"]`), bp = center(el);
            let button, axes;
            if (buttonFirst) { button = begin(bp); axes = beginAxes(); }
            else { axes = beginAxes(); button = begin(bp); }
            let s = snapshot();
            assert(s.pointers === 3 && s.actions.includes(action), '按键与两轴不能三指组合');
            assert(s.owners.left === axes.left && s.owners.right === axes.right, '动作键抢占轴');
            if (buttonFirst) {
              const left = [...s.left]; end(button,bp); s=snapshot();
              assert(s.pointers===2 && !s.actions.length && s.left.every((v,i)=>close(v,left[i])) && s.owners.right===axes.right, '释放按键影响轴');
              end(axes.left,axes.p.left); s=snapshot();
              assert(s.owners.right===axes.right && s.feedback.right.visible && s.left.every(v=>v===0), '释放左轴影响右轴');
              end(axes.right,axes.p.right);
            } else {
              end(axes.left,axes.p.left); s=snapshot();
              assert(s.actions.includes(action) && s.owners.right===axes.right, '释放左轴影响动作或右轴');
              end(axes.right,axes.p.right); s=snapshot();
              assert(s.actions.includes(action) && s.pointers===1, '释放右轴影响动作');
              end(button,bp);
            }
            assert(neutral(snapshot()), '组合结束存在残留输入');
          });
        }
      }
      await test(`${layout}/${orientation} 同键多指贡献`, () => {
        const p=center(d.querySelector('[data-game="A"]')), one=begin(p), two=begin(p);
        assert(snapshot().pointers===2 && snapshot().actions.includes('A'), '同键未聚合');
        end(one,p); assert(snapshot().actions.includes('A') && snapshot().pointers===1, '释放一指提前释放同键');
        end(two,p); assert(neutral(snapshot()), '同键结束未释放');
      });
      await test(`${layout}/${orientation} 常驻系统键点按保留双轴`, () => {
        const axes=beginAxes(), prior=snapshot();
        for(const action of systems) {
          const p=center(d.querySelector(`[data-game="${action}"]`)), id=begin(p);
          assert(snapshot().actions.includes(action) && snapshot().owners.left===axes.left && snapshot().owners.right===axes.right, action+' 接管了游戏输入');
          end(id,p);
          assert(snapshot().pointers===2 && snapshot().left.every((v,i)=>close(v,prior.left[i])) && snapshot().feedback.left.visible && snapshot().feedback.right.visible, action+' 释放影响双轴');
        }
      });
      await test(`${layout}/${orientation} 菜单释放、inert 与焦点归还`, () => {
        d.getElementById('app-menu').focus(); beginAxes();
        const a=center(d.querySelector('[data-game="A"]')); begin(a);
        click('#app-menu');
        assert(snapshot().menu && neutral(snapshot()) && d.activeElement.id==='resume', '菜单未释放或未聚焦');
        for (const id of ['game-keys','app-menu']) assert(d.getElementById(id).inert, id+' 未 inert');
        begin(a); assert(neutral(snapshot()), '菜单接管仍接受游戏输入');
        d.dispatchEvent(new w.KeyboardEvent('keydown',{bubbles:true,key:'Tab'}));
        assert(d.activeElement.id==='resume', '菜单焦点未锁定');
        d.dispatchEvent(new w.KeyboardEvent('keydown',{bubbles:true,key:'Escape'}));
        assert(!snapshot().menu && d.activeElement.id==='app-menu', '退出菜单未归还焦点');
      });
      await test(`${layout}/${orientation} 布局切换与视口重算释放`, async () => {
        beginAxes(); click(`.controls [data-layout="${layout==='fusion'?'standard':'fusion'}"]`);
        assert(neutral(snapshot()) && !snapshot().feedback.left.visible && !snapshot().feedback.right.visible, '换布局未释放');
        click(`.controls [data-layout="${layout}"]`); await settleLayout();
        beginAxes(); click(`.controls [data-orientation="${orientation==='portrait'?'landscape':'portrait'}"]`);
        assert(neutral(snapshot()), '旋转未释放');
        click(`.controls [data-orientation="${orientation}"]`); await settleLayout();
        beginAxes(); const phone=d.getElementById('phone'), before=phone.style.width;
        try {
          const originalWidth=phone.getBoundingClientRect().width;
          phone.style.width=(originalWidth*0.9)+'px';
          assert(phone.getBoundingClientRect().width<originalWidth-1, '测试没有真实改变尺寸');
          const deadline=w.performance.now()+1000;
          while(!neutral(snapshot()) && w.performance.now()<deadline) await wait(25);
          assert(neutral(snapshot()), 'ResizeObserver 未释放');
        } finally { phone.style.width=before; await settleLayout(); }
      });
    }
  }

  for (const orientation of ['landscape','portrait']) {
    await configure('fusion',orientation);
    await test(`fusion/${orientation} 跟手圆块与静止归零`, async () => {
      const p=anchors(), left=begin(p.left), right=begin(p.right);
      let s=snapshot();
      assert(s.feedback.left.visible && s.feedback.right.visible && [...s.left,...s.right].every(v=>v===0), '落指未显示或初值跳变');
      pointer('pointermove',left,moved(p.left)); pointer('pointermove',right,moved(p.right)); s=snapshot();
      for (const side of ['left','right']) {
        assert(close(s.feedback[side].x,moved(p[side]).x) && close(s.feedback[side].y,moved(p[side]).y), side+' 圆块未跟手');
        const el=d.getElementById(side==='left'?'move-feedback':'look-feedback'), r=rect(el);
        assert(close(r.w,36) && close(r.h,36) && w.getComputedStyle(el).pointerEvents==='none', side+' 反馈尺寸/穿透不符合设计');
      }
      const leftValue=[...s.left]; await wait(40); s=snapshot();
      assert(s.right.every(v=>v===0) && s.feedback.right.visible && s.left.every((v,i)=>close(v,leftValue[i])), '停手语义或归属反馈错误');
      end(left,p.left,'lostpointercapture'); assert(!snapshot().feedback.left.visible && snapshot().feedback.right.visible, '左 capture 取消影响右反馈');
      end(right,p.right,'pointercancel'); assert(neutral(snapshot()) && !snapshot().feedback.right.visible, '取消未立即隐藏');
    });
    await test(`fusion/${orientation} 边缘落指保留实际输入原点`, () => {
      const g=snapshot().geometry, p={x:g.move.x+8,y:g.move.y+g.move.h/2}, id=begin(p);
      assert(snapshot().owners.left===id && snapshot().left.every(v=>v===0), '边缘初值跳变');
      pointer('pointermove',id,{x:p.x+20,y:p.y-10});
      assert(close(snapshot().left[0],20/42) && close(snapshot().left[1],10/42), '图形约束移动了输入原点');
      end(id,p); const again=begin(p); assert(snapshot().left.every(v=>v===0), '重落继承旧偏移'); end(again,p);
    });
    await test(`fusion/${orientation} 区域与按钮锁定归属`, () => {
      const p=anchors(), bp=center(d.querySelector('[data-game="A"]'));
      const right=begin(p.right); pointer('pointermove',right,bp);
      assert(!snapshot().actions.length && snapshot().owners.right===right, '滑过 A 补按或抢轴'); end(right,bp);
      const button=begin(bp); pointer('pointermove',button,p.right);
      assert(snapshot().actions.includes('A') && snapshot().owners.right===null && snapshot().right.every(v=>v===0), 'A 滑入区域自动转交'); end(button,p.right);
      const lp=center(d.querySelector('[data-game="Right"]')), left=begin(p.left); pointer('pointermove',left,lp);
      assert(!snapshot().actions.length && snapshot().owners.left===left, '左移动滑过方向键补按'); end(left,lp);
    });
    await test(`fusion/${orientation} 每轴唯一归属、不自动接管`, () => {
      for(const side of ['left','right']) {
        const p=anchors()[side], one=begin(p), two=begin(moved(p));
        assert(snapshot().pointers===1 && snapshot().owners[side]===one, side+' 被第二指抢占');
        end(one,p); assert(snapshot().owners[side]===null && neutral(snapshot()), side+' 第二指自动接管');
        pointer('pointermove',two,p); assert(neutral(snapshot()), side+' 未归属指产生输出');
        end(two,p); const three=begin(p); assert(snapshot().owners[side]===three, side+' 重新落指无法归属'); end(three,p);
      }
    });
    await test(`fusion/${orientation} 空白区域 DOM 网格命中不被按钮整侧屏蔽`, () => {
      const g=snapshot().geometry;
      const excluded=[...d.querySelectorAll('#game-keys button'),d.getElementById('app-menu')].map(rect);
      const ap=center(d.querySelector('[data-game="A"]')), action=begin(ap);
      let checked=0;
      for(const side of ['left','right']) {
        const zone=g[side==='left'?'move':'look'];
        for(let x=zone.x+12;x<zone.x+zone.w-8;x+=28) for(let y=zone.y+12;y<zone.y+zone.h-8;y+=28) {
          const p={x,y}; if(excluded.some(r=>inRect(p,r))) continue;
          const id=begin(p); assert(snapshot().owners[side]===id, side+' 空白命中被屏蔽 '+JSON.stringify(p));
          end(id,p); checked++;
        }
      }
      assert(checked>40 && snapshot().actions.includes('A'),'网格覆盖不足或释放了已有动作');
      end(action,ap);
      geometryResults.push({layout:'fusion',orientation,heldAction:'A',emptyZoneDOMSamples:checked});
    });
    await test(`fusion/${orientation} RT 普通语义与显式拖动增强`, () => {
      const el=d.getElementById('rt-drag'), rt=center(d.querySelector('[data-game="RT"]'));
      const change = value => {el.checked=value;el.dispatchEvent(new w.Event('change',{bubbles:true}));};
      const off=begin(rt); pointer('pointermove',off,moved(rt));
      assert(snapshot().actions.includes('RT') && snapshot().owners.right===null && snapshot().right.every(v=>v===0), 'RT 默认产生转向'); end(off,rt);
      change(true); const on=begin(rt);
      assert(snapshot().actions.includes('RT') && snapshot().right.every(v=>v===0), 'RT 输入延迟或初值跳变');
      pointer('pointermove',on,{x:rt.x+3,y:rt.y}); assert(snapshot().right.every(v=>v===0), 'RT 阈值前转向');
      pointer('pointermove',on,moved(rt)); assert(snapshot().right.some(v=>v!==0) && snapshot().actions.includes('RT'), 'RT 增强不同时输出');
      end(on,rt); assert(neutral(snapshot()), 'RT 增强结束未同时释放');
      const p=anchors().right, owner=begin(p), blocked=begin(rt); pointer('pointermove',blocked,moved(rt));
      assert(snapshot().owners.right===owner && snapshot().actions.includes('RT'), 'RT 抢夺已有右轴');
      end(owner,p); pointer('pointermove',blocked,moved(rt)); assert(snapshot().owners.right===null && snapshot().right.every(v=>v===0), 'RT 自动接管右轴');
      end(blocked,rt); change(false);
    });
  }

  await configure('fusion','landscape','visible');
  await test('明暗页面、键盘操作与设置命中', () => {
    for(const theme of ['dark','light']) {
      if(d.documentElement.dataset.theme!==theme) click('#theme-toggle');
      assert(d.documentElement.dataset.theme===theme, '主题未切换');
      const a=d.querySelector('[data-game="A"]'), style=w.getComputedStyle(a);
      assert(style.color==='rgb(255, 255, 255)' && style.backgroundColor==='rgb(23, 25, 27)', '高可见未保持局部实色与白字');
    }
    const el=d.querySelector('[data-game="L3"]'); el.focus();
    el.dispatchEvent(new w.KeyboardEvent('keydown',{key:'Enter',bubbles:true}));
    assert(snapshot().actions.includes('L3'), 'L3 键盘按下未响应');
    el.dispatchEvent(new w.KeyboardEvent('keyup',{key:'Enter',bubbles:true})); assert(neutral(snapshot()), 'L3 键盘释放失败');
    const controls=[...d.querySelectorAll('.controls button,.quiet-btn,.experiment')];
    assert(controls.every(el=>el.getBoundingClientRect().height>=43.99), '页面设置小于 44 CSS px');
  });
  if(d.documentElement.dataset.theme!=='dark') click('#theme-toggle');
  await configure('fusion','landscape','quiet');
  const report={schema:1,scope:'offline-browser-concept-only',userAgent:w.navigator.userAgent,
    viewport:{width:w.innerWidth,height:w.innerHeight},total:results.length,passed:results.filter(r=>r.pass).length,
    failures:results.filter(r=>!r.pass),results,geometry:geometryResults,
    limitations:['合成 PointerEvent 不验证真实多指、浏览器触点捕获或系统手势。','44 是设计坐标单位，网页缩放后不等同于 iPhone pt。','未运行 App、XCTest、真实串流或握持疲劳验收。']};
  w.__touchReplayReport=report;
  return report;
};

// CDP 视口模拟未获工具支持时，以同源 srcdoc 验证 CSS 断点和子文档 DOM 命中。
window.runTouchConceptViewportReplay = async function(width, height = 798) {
  const clone=document.documentElement.cloneNode(true);
  clone.querySelectorAll('script[src],iframe').forEach(el=>el.remove());
  clone.querySelector('#phone').style.width='';
  const frame=document.createElement('iframe');
  frame.title=`离线布局验证 ${width}×${height}`;
  Object.assign(frame.style,{position:'fixed',left:'0',top:'0',width:width+'px',height:height+'px',border:'0',zIndex:'1000',background:'#07090b'});
  const loaded=new Promise((resolve,reject)=>{frame.onload=resolve;frame.onerror=reject;});
  frame.srcdoc='<!doctype html>'+clone.outerHTML;
  document.body.append(frame);
  try {
    await loaded;
    const report=await window.runTouchConceptReplay(frame.contentWindow);
    report.viewportMethod='same-origin iframe/srcdoc; CSS viewport only';
    report.pageOverflow=frame.contentDocument.documentElement.scrollWidth>width;
    (window.__touchViewportReports ||= []).push(report);
    return report;
  } finally { frame.remove(); }
};
