/* About page 4-4-2 Acemoglu-Restrepo task-model figure.
   Plays once automatically when scrolled into view (IntersectionObserver), then holds.
   Starts fully rendered in the final state if JS is off or prefers-reduced-motion is set. */
(function(){
  const root = document.getElementById('wq-labor-model');
  if(!root) return;

  const reduced = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;

  const TASKS = [
    {l1:'API pulls',      l2:'& scripts'},
    {l1:'Clean &',        l2:'merge data'},
    {l1:'Build new',      l2:'charts'},
    {l1:'Policy',         l2:'summaries'},
    {l1:'Macro',          l2:'monitoring', augL1:'Living data', augL2:'systems'},
    {l1:'Judgment',       l2:'& tradeoffs'},
    {l1:'Real-world &',   l2:'political reality', sm:true},
    {l1:'Public',         l2:'argument'},
    {l1:'Stress-testing', l2:'ideas', sm:true},
    {l1:'Cross-domain',   l2:'models', sm:true}
  ];

  // 4-4-2 split: 4 automated/dropped | 4 augmented human choke points | 2 genuinely new tasks
  const TASK_STATES = [
    {
      roles: ['auto','me','me','me','me','me','me','me','off','off'],
      heights: [74, 74, 74, 74, 74, 74, 74, 74, 74, 74],
      edgeAfter: 1, edgeLbl: 'Automated edge (I)', wMine: 1.0, wNew: 0, wFreed: 0,
      aug: false, risk: false,
      msg: '<strong>Before AI:</strong> Scripts already automated basic data pulls; seven tasks—from cleaning data and building charts to macro monitoring and public argument—filled a representative econ work week.'
    },
    {
      roles: ['auto','ai','ai','ai','me','me','me','me','off','off'],
      heights: [74, 74, 74, 74, 74, 74, 74, 74, 74, 74],
      edgeAfter: 4, edgeLbl: 'AI edge (I)', wMine: 0.57, wNew: 0, wFreed: 0.43,
      aug: false, risk: true,
      msg: '<span class="warn">1. Automation (displacement):</span> AI takes data cleaning, building new charts, and policy summaries. Over 40% of the week opens up—and if nothing absorbs it, pay falls or jobs shrink.'
    },
    {
      roles: ['drop','drop','ai','ai','me','me','me','me','new','new'],
      heights: [52, 52, 64, 64, 108, 108, 108, 108, 96, 96],
      edgeAfter: 4, edgeLbl: 'AI edge (I)', wMine: 0.65, wNew: 0.35, wFreed: 0,
      aug: true, risk: false,
      msg: '<strong>2. Productivity &amp; new tasks:</strong> Macro monitoring upgrades into living data systems alongside judgment, political reality, and public argument (rising above the pre-AI output/hr line), while stress-testing ideas and cross-domain models enter on the right.'
    }
  ];

  const PAL = {
    drop: {fill:'#f2f6f6', stroke:'#d2dfe0', ink:'#8b95a0', tag:'Dropped'},
    auto: {fill:'#16191d', stroke:'#16191d', ink:'#ffffff', tag:'Automated'},
    ai:   {fill:'#16191d', stroke:'#16191d', ink:'#ffffff', tag:'AI'},
    me:   {fill:'#0f5c66', stroke:'#0f5c66', ink:'#ffffff', tag:'Me'},
    new:  {fill:'#d55e00', stroke:'#d55e00', ink:'#ffffff', tag:'New'},
    off:  {fill:'#ffffff', stroke:'#d2dfe0', ink:'#8b95a0', tag:'Not yet'}
  };

  const tilesG = document.getElementById('ab-tiles');
  const ribbonsG = document.getElementById('ab-ribbons');
  const edgeG = document.getElementById('ab-edge');
  const edgeLbl = document.getElementById('ab-edge-lbl');
  const baseLine = document.getElementById('ab-base-line');
  const baseLbl = document.getElementById('ab-base-lbl');
  const augBrk = document.getElementById('ab-aug-brk');
  const newBrk = document.getElementById('ab-new-brk');
  const riskNote = document.getElementById('ab-risk-note');
  const augNote = document.getElementById('ab-aug-note');
  const taskStatus = document.getElementById('ab-task-status');
  const taskBtns = Array.from(document.querySelectorAll('[data-ab-task]'));
  const taskReplay = document.getElementById('ab-task-replay');

  let taskTimers = [];
  function clearTaskTimers(){ taskTimers.forEach(clearTimeout); taskTimers = []; }

  function drawTask(idx){
    const st = TASK_STATES[idx];
    taskBtns.forEach(b => b.setAttribute('aria-pressed', String(Number(b.dataset.abTask) === idx)));

    const tileW = 80, gap = 7, startX = 18, yBottom = 162, baseTop = 88;
    const wm = 600 * st.wMine, wn = 600 * st.wNew, wf = 600 * st.wFreed;

    const edgeX = startX + st.edgeAfter * (tileW + gap) - gap / 2;
    edgeG.setAttribute('transform', `translate(${edgeX.toFixed(1)}, 0)`);
    edgeLbl.textContent = st.edgeLbl;

    tilesG.innerHTML = '';
    ribbonsG.innerHTML = '';

    const meIdx = [], newIdx = [];
    st.roles.forEach((r, i) => { if(r === 'me') meIdx.push(i); if(r === 'new') newIdx.push(i); });

    TASKS.forEach((t, i) => {
      const r = st.roles[i], p = PAL[r], h = st.heights[i];
      const x = startX + i * (tileW + gap);
      const yTop = yBottom - h;
      const dash = r === 'off' ? ' stroke-dasharray="4 3"' : '';
      const fSize = t.sm ? '9.8' : '11';

      let capSvg = '';
      if(st.aug && r === 'me' && yTop < baseTop){
        const capH = baseTop - yTop;
        capSvg = `
          <rect x="${x}" y="${yTop}" width="${tileW}" height="${capH}" rx="2" fill="#e3f0f1" stroke="#0f5c66" stroke-width="1.4"/>
          <text x="${x+tileW/2}" y="${yTop + capH/2 + 4}" font-size="11" font-weight="600" fill="#0f5c66" text-anchor="middle">↑ More / hr</text>
        `;
      } else if(st.aug && r === 'new' && yTop < baseTop){
        const capH = baseTop - yTop;
        capSvg = `
          <rect x="${x}" y="${yTop}" width="${tileW}" height="${capH}" rx="2" fill="#fde8e4" stroke="#d55e00" stroke-width="1.4"/>
          <text x="${x+tileW/2}" y="${yTop + capH/2 + 4}" font-size="10.5" font-weight="600" fill="#d55e00" text-anchor="middle">NEW</text>
        `;
      }

      const bodyY = capSvg ? baseTop : yTop;
      const bodyH = capSvg ? (yBottom - baseTop) : h;
      const l1Y = bodyY + (bodyH >= 64 ? 25 : 21);
      const l2Y = bodyY + (bodyH >= 64 ? 40 : 35);
      const tagY = bodyY + bodyH - 11;
      const txt1 = (st.aug && t.augL1) ? t.augL1 : t.l1;
      const txt2 = (st.aug && t.augL2) ? t.augL2 : t.l2;

      tilesG.insertAdjacentHTML('beforeend',
        `<g>
          ${capSvg}
          <rect x="${x}" y="${bodyY}" width="${tileW}" height="${bodyH}" rx="2" fill="${p.fill}" stroke="${p.stroke}" stroke-width="1.4"${dash}/>
          <text x="${x+tileW/2}" y="${l1Y}" font-size="${fSize}" font-weight="600" fill="${p.ink}" text-anchor="middle">${txt1}</text>
          <text x="${x+tileW/2}" y="${l2Y}" font-size="${fSize}" font-weight="600" fill="${p.ink}" text-anchor="middle">${txt2}</text>
          ${bodyH >= 58 ? `<text x="${x+tileW/2}" y="${tagY}" font-size="10.5" fill="${p.ink}" opacity="0.86" text-anchor="middle">${p.tag}</text>` : ''}
        </g>`
      );

      if(r === 'me'){
        const k = meIdx.indexOf(i), segW = wm / meIdx.length;
        const bx0 = 150 + k * segW, bx1 = bx0 + segW;
        const tx0 = x + 10, tx1 = x + tileW - 10;
        ribbonsG.insertAdjacentHTML('beforeend',
          `<path d="M ${tx0} ${yBottom} C ${tx0} 214, ${bx0} 214, ${bx0} 262 L ${bx1} 262 C ${bx1} 214, ${tx1} 214, ${tx1} ${yBottom} Z" fill="#0f5c66" opacity="0.14"/>`
        );
      } else if(r === 'new'){
        const k = newIdx.indexOf(i), segW = wn / newIdx.length;
        const bx0 = 150 + wm + k * segW, bx1 = bx0 + segW;
        const tx0 = x + 10, tx1 = x + tileW - 10;
        ribbonsG.insertAdjacentHTML('beforeend',
          `<path d="M ${tx0} ${yBottom} C ${tx0} 214, ${bx0} 214, ${bx0} 262 L ${bx1} 262 C ${bx1} 214, ${tx1} 214, ${tx1} ${yBottom} Z" fill="#d55e00" opacity="0.16"/>`
        );
      }
    });

    const setR = (id, x, w) => {
      const e = document.getElementById(id);
      e.setAttribute('x', x.toFixed(1));
      e.setAttribute('width', Math.max(0, w).toFixed(1));
    };
    setR('ab-w-mine',  150, wm);
    setR('ab-w-new',   150 + wm, wn);
    setR('ab-w-freed', 150 + wm + wn, wf);

    const lm = document.getElementById('ab-wl-mine');
    lm.setAttribute('x', (150 + wm/2).toFixed(1));
    lm.textContent = idx === 0 ? 'All 7 tasks (100%)' : `Judgment & monitoring (${Math.round(st.wMine*100)}%)`;

    const ln = document.getElementById('ab-wl-new');
    ln.setAttribute('x', (150 + wm + wn/2).toFixed(1));
    ln.setAttribute('opacity', wn > 60 ? '1' : '0');
    ln.textContent = `New tasks (${Math.round(st.wNew*100)}%)`;

    const lf = document.getElementById('ab-wl-freed');
    lf.setAttribute('x', (150 + wm + wn + wf/2).toFixed(1));
    lf.setAttribute('opacity', wf > 60 ? '1' : '0');
    lf.textContent = `Freed hours (${Math.round(st.wFreed*100)}%)`;

    baseLine.setAttribute('opacity', st.aug ? '1' : '0');
    baseLbl.setAttribute('opacity', st.aug ? '1' : '0');
    augBrk.setAttribute('opacity', st.aug ? '1' : '0');
    newBrk.setAttribute('opacity', st.aug ? '1' : '0');
    riskNote.setAttribute('opacity', st.risk ? '1' : '0');
    augNote.setAttribute('opacity', st.aug ? '1' : '0');
    taskStatus.innerHTML = st.msg;
  }

  function playTask(){
    clearTaskTimers();
    if(reduced){ drawTask(2); return; }
    drawTask(0);
    taskTimers.push(setTimeout(() => drawTask(1), 1500));
    taskTimers.push(setTimeout(() => drawTask(2), 3900));
  }

  taskBtns.forEach(b => b.addEventListener('click', () => {
    clearTaskTimers();
    drawTask(Number(b.dataset.abTask));
  }));
  taskReplay.addEventListener('click', playTask);
  drawTask(2);

  let taskPlayedOnce = false;
  if(!reduced && 'IntersectionObserver' in window){
    const io = new IntersectionObserver(entries => {
      entries.forEach(entry => {
        if(entry.isIntersecting && !taskPlayedOnce){
          taskPlayedOnce = true;
          playTask();
          io.disconnect();
        }
      });
    }, { threshold: 0.45 });
    io.observe(root);
  }
})();
