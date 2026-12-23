// 取指前端：F0 给地址 → F1 块 RAM 出指令 → F2 看指令、定下一个地址 → 取指缓冲
//   F0：下一地址预测器（NLP）当拍猜出下一个取指地址，猜对就没有空拍
//   F2：用指令内容、TAGE 和返回地址栈算出准确的预测，和 F0 猜的不一样就改道（损失 2 拍）
// 一次取 4 条连续的指令，起始地址不需要对齐，但是不跨 256 字节（PKB）的边界，跨过去的那几条不要。
// 这样每个 bank 的地址只有低 4 位要加 1（正好一级），高位从寄存器直接到 RAM；全核最长的几根线里就有它。
module ifu import rv_pkg::*; #(parameter logic [31:0] RESET_PC = RAM_BASE) (
  input  logic                    clk, rst,
  output logic [3:0][RAM_AW-5:0]  im_addr,
  input  logic [3:0][31:0]        im_rdata,
  // 后端改道，比较出结果的下一拍才告诉前端
  input  logic                    rdq, rdq3,      // 上一拍后端要改道；是 E3 要的（比 E1 的老，同时来时听 E3 的）
  input  logic [31:0]             rd_pc,          // 去哪里
  // 恢复用的数据，改道条件还没算出来的那一拍就给
  input  logic                    rd3_fix,        // E3 改道时要不要恢复历史和返回地址栈（E1 改道总是要）
  input  hist_t                   rd3_hist, rd1_hist,
  input  logic [RASW-1:0]         rd3_ras, rd1_ras,
  // FTQ 读口
  input  logic [PKTW-1:0]         ftq_ra,
  output ftq_t                    ftq_rd,
  // 训练
  input  bpupd_t                  upd,
  input  logic                    upd_ok,         // 下一拍：这个分支确实提交了
  input  logic                    nlp_sel,        // E3 有 jalr 猜错了目标，可能要更新 NLP
  input  logic                    nlp_ok,         // 下一拍：它确实提交了
  input  logic [NLPW+NLPT-1:0]    nlp_wkey,
  input  logic [1:0]              nlp_wslot,
  input  logic [31:0]             nlp_wtgt,
  // 送给发射窗口。先用队列里的，不够再接上 F2 当拍译码的
  output logic [3*W:1]            th,             // th[c]：窗口、队列、F2 当拍的加起来至少有 c 条
  output uc_t  [W-1:0]            f_u,            // F2 当拍的，按程序顺序
  output uc_t  [3:0]              q_u,            // 队列每个 bank 最前面的一条，编号除以 4 余几就在第几个
  output logic [1:0]              wbank,          // 窗口里第 0 条在哪个 bank
  output up_t  [W-1:0]            win_p,          // 窗口里各条指令的其余字段（从缓冲的 RAM 读）
  input  logic [W-1:0]            g,              // 后端每个口自己能不能发（晚）
  input  logic [CW-1:0]           kn              // 这拍发射了几条 = 从 0 口开始连续能发的（更晚）
);
  typedef struct packed { logic hit; logic [1:0] slot; logic [31:0] tgt; } nlp_t;

  // ================= 改道 =================
  // 后端改道（rdq）那一拍：把目标写进 pc0，恢复历史和返回地址栈，清队列，F0..F2 里的包全部作废。下一拍 F0 开始取正确的路径
  logic                rdq2;                      // 上一拍是 rdq
  logic                ovr;                       // F2 改道
  logic                osel;                      // 上一拍 F2 改道了：历史用 h2q
  logic                fixq;
  hist_t               hist0, hist0m, h1q, h2q, h3q, hist2n;
  logic [RASW-1:0]     ras_p, r1q, r3q;
  assign hist0m = osel ? h2q : hist0;
  always_ff @(posedge clk) begin
    rdq2 <= rdq || rst;
    osel <= ovr && !rdq && !rst;
    h1q  <= rd1_hist; h2q <= hist2n; h3q <= rd3_hist;
    r1q  <= rd1_ras;                 r3q <= rd3_ras;  fixq <= rd3_fix;
  end

  // ================= F0 =================
  // ovr、NLP 命中都很晚，让它们只过最后一级选择；不要综合成时钟使能（那样要多绕一段）
  (* extract_enable = "no" *) logic [31:0] pc0;
  (* keep = "true" *) logic [31:0] pc0n;     // F2 不改道、NLP 没命中时的下一个地址
  (* keep = "true" *) logic [2:0]  nhg;      // NLP 标签每 3 位一组比较
  logic        nsel, osl;                    // 用 NLP 给的地址；F2 要改道而且后端没有要改道
  logic        hsel, hrs;                    // 历史：同 nsel（各放一份）；后端改道要恢复
  (* keep = "true" *) hist_t hps, hbe;       // 历史的候选值：压入 NLP 猜的跳转；后端改道时恢复成什么
  logic        go;                            // 缓冲有空位才取
  logic        x0;                            // 这个包碰到了 256 字节边界，不满 4 条
  logic [31:0] seq0;                          // 顺着取的下一个地址
  nlp_t        n0;
  logic [31:0] npc2;

  // 只记目标在 RAM 里的，所以目标地址只存低 RAM_AW 位，核对的时候也短
  localparam int NLPD = 1 + NLPT + 2 + RAM_AW - 2;
  logic [NLPD-1:0] nr, nwd;                                                   // {有效, 标签, slot, 目标[RAM_AW-1:2]}：读出来的、要写的
  logic            nwe;
  logic [NLPW-1:0] nwa;
  // 每位单独一个 128 × 1：这样用 slice 自带的 F7 拼成 128 深。写成一整个宽的，综合会用两个 64 深的再拿 LUT 选，多一级
  for (genvar b = 0; b < NLPD; b++) begin : g_nlp
    (* ram_style = "distributed" *) logic mem [0:(1<<NLPW)-1];
    initial for (int i = 0; i < (1<<NLPW); i++) mem[i] = 1'b0;
    always_ff @(posedge clk) if (nwe) mem[nwa] <= nwd[b];
    assign nr[b] = mem[pc0[2 +: NLPW]];
  end
  for (genvar k = 0; k < 3; k++) begin : g_nh
    assign nhg[k] = nr[RAM_AW + 3*k +: 3] == pc0[2+NLPW + 3*k +: 3];         // 标签在 [RAM_AW +: NLPT]，NLPT = 9
  end
  assign n0.hit  = nr[NLPD-1] && &nhg;
  and6 u_nsel (.a({!rdq, go, nr[NLPD-1], nhg}), .y(nsel));          // 单独的小模块：不和 n0.hit 合并，少一级
  and6 u_hsel (.a({!rdq, go, nr[NLPD-1], nhg}), .y(hsel));
  assign n0.slot = nr[RAM_AW-1 -: 2];
  assign n0.tgt  = {RAM_BASE[31:RAM_AW], nr[RAM_AW-3:0], 2'b00};

  for (genvar b = 0; b < 4; b++) begin : g_ia
    assign im_addr[b] = {pc0[RAM_AW-1:PKB], pc0[PKB-1:4] + (PKB-4)'(2'(b) < pc0[3:2])};
  end
  assign x0   = &pc0[PKB-1:4] && pc0[3:2] != 2'd0;
  assign seq0 = {pc0[31:4] + 28'd1, x0 ? 2'd0 : pc0[3:2], 2'b00};

  assign pc0n = rdq ? rd_pc : go ? seq0 : pc0;
  assign hps  = hist_push(hist0m, pc0 + {28'd0, n0.slot, 2'b00}, n0.tgt);
  assign hbe  = rdq3 ? h3q : h1q;
  assign hrs  = rdq && (!rdq3 || fixq);
  always_ff @(posedge clk) begin
    if (rst) pc0 <= RESET_PC; else pc0 <= osl ? npc2 : nsel ? n0.tgt : pc0n;
    if (rst) hist0 <= '0; else hist0 <= hsel ? hps : hrs ? hbe : hist0m;          // hsel 时 rdq 一定是 0
  end

  // ================= F1 =================
  logic        v1, x1;
  logic [31:0] pc1;
  hist_t       hist1;
  nlp_t        n1;
  always_ff @(posedge clk) begin
    v1    <= go && !rdq && !ovr && !rst;
    pc1   <= pc0; x1 <= x0;
    hist1 <= hist0m;
    n1    <= n0;
  end
  bpmeta_t [3:0] tm;                         // 到 F2 才出来
  // 按 bank 预译码：分支、jal、jalr、是不是调用、是不是返回。
  // 前三个只看 [6:2]，正好一级：低两位不是 11 的指令一定报异常，当成跳转也没关系
  logic [3:0] pjal, pjalr, plk, prt, ptk, ptko;           // ptk：按 bank 排；ptko：按程序顺序排
  (* keep = "true" *) logic [3:0] pbr, pjmp;      // 固定下来：预测器的最后一级正好用满 6 个输入
  assign pjmp = pjal | pjalr;
  pd_t  [3:0] ppd;
  always_comb for (int b = 0; b < 4; b++) begin
    pbr[b]   = im_rdata[b][6:2] == 5'b11000;
    pjal[b]  = im_rdata[b][6:2] == 5'b11011;
    pjalr[b] = im_rdata[b][6:2] == 5'b11001;
    plk[b]   = im_rdata[b][11:7] == 5'd1 || im_rdata[b][11:7] == 5'd5;
    prt[b]   = im_rdata[b][19:15] == 5'd1 || im_rdata[b][19:15] == 5'd5;
    ppd[b]   = predec(im_rdata[b]);
  end
  // 直接送窗口的前 W 条：先按位置把指令选出来（一级），再预译码（一级，写不写 rd 要两级）。
  // 反过来写（每个 bank 先译码再选），综合会做成三四级，而块 RAM 出来到这里是最紧的几条路之一
  (* keep = "true" *) logic [W-1:0][25:2] fil;
  (* keep = "true" *) logic [W-1:0][2:0]  fih;       // [30]、[29]、[27]：funct7 里只有这几位和 [25] 有区别
  logic [W-1:0][31:0] fin;
  always_comb for (int n = 0; n < W; n++) begin
    logic [1:0] b;
    b = pc1[3:2] + 2'(n);
    fil[n] = im_rdata[b][25:2]; fih[n] = {im_rdata[b][30:29], im_rdata[b][27]};
    fin[n] = {1'b0, fih[n][2:1], 1'b0, fih[n][0], 1'b0, fil[n], 2'b11};
  end
  bpu_tage u_tage (.clk, .pc(pc0), .hist(hist0m), .br(pbr), .jmp(pjmp), .slot(pc1[3:2]), .tk(ptk), .tko(ptko), .meta(tm), .upd, .upd_ok);

  // ================= F2 =================
  // 指令在 F1 就按"要写进队列的哪个 bank"排好，F2 译码完直接写，不用再转一次方向。
  // 按程序顺序排的有：判断跳转用的几个标志；直接送窗口的前 W 条（pfp、rdp、wep、rsap、rsbp），也是为了少转一次方向
  (* max_fanout = 200 *) logic v2;
  (* keep = "true" *) logic v2n;                    // 同 v2，只给数条数的那部分用（v2 要带动所有写使能，扇出很大）
  logic [FPW-1:0]    tail;                          // 队列尾：下一条写到哪里
  logic [1:0]        tn;                            // 下一拍的 tail[1:0]
  logic [3:0][31:0]  pcb, insb;                     // 按 bank 排
  logic [3:0]        ptk2;                          // F1 的 ptk，按 RAM 的 bank 排：F1 那边很紧，留到这里再换顺序
  logic [3:0][1:0]   mq;                            // 队列的 bank i 放的那条来自 RAM 的哪个 bank
  pd_t  [3:0]        pd2;
  pf_t  [W-1:0]      pfp;
  logic [W-1:0][4:0] rdp;
  logic [W-1:0]      wep;
  // "不读就清零"不要做成触发器的复位端：复位端要求提前更久到，而指令刚从块 RAM 出来已经很晚
  (* extract_reset = "no" *) logic [W-1:0][4:0] rsap, rsbp;
  logic [31:0]       pc2p16;
  hist_t             hist2;
  nlp_t              n2;
  logic [3:0]        tk2, br2, jalr2, lk2, rt2;     // 按程序顺序排。tk2：包在这一条跳走；br2：分支；lk2：rd 是 x1、x5；rt2：rs1 是 x1、x5
  logic              fault2;                        // 取指地址越界：包里只有一条
  logic [2:0]        cnt2, num2;                    // 取回来几条；到跳走的那条为止有几条
  logic [NLPW+NLPT-1:0] key2;
  // NLP 猜在哪个位置跳，就把那一条单独留一份，F2 只核对这一个目标
  logic [1:0]        nb1;
  logic [31:0]       ni1, npcs2, nimm2;
  logic              njalr2, nrt2;
  (* direct_reset = "yes" *) logic [3:0] tz;     // 不要的、越界的都不算跳。这个条件很早，直接接触发器的复位端，不占 tk2 那条路的级数
  always_comb for (int i = 0; i < 4; i++) tz[i] = pc1[31:RAM_AW] != RAM_BASE[31:RAM_AW] || (x1 && {1'b0, pc1[3:2]} + 3'(i) >= 3'd4);
  assign nb1 = pc1[3:2] + n1.slot;
  assign ni1 = im_rdata[nb1];
  assign tn  = tail[1:0] + (v2 ? num2[1:0] : 2'd0);
  always_ff @(posedge clk) begin
    v2     <= v1 && !rdq && !ovr && !rst; v2n <= v1 && !rdq && !ovr && !rst;
    ptk2   <= ptk;
    hist2  <= hist1;
    n2     <= n1;
    key2   <= pc1[2 +: NLPW+NLPT];
    fault2 <= pc1[31:RAM_AW] != RAM_BASE[31:RAM_AW];
    pc2p16 <= {pc1[31:4] + 28'd1, x1 ? 2'd0 : pc1[3:2], 2'b00};
    cnt2   <= pc1[31:RAM_AW] != RAM_BASE[31:RAM_AW] ? 3'd1 : x1 ? 3'd4 - {1'b0, pc1[3:2]} : 3'd4;
    for (int i = 0; i < 4; i++) begin
      logic [1:0] b, n, m;
      n = 2'(i) - tn;                           // 队列的 bank i 放包里的第 n 条，它在 RAM 的 bank m
      m = pc1[3:2] + n;
      pcb[i]   <= {pc1[31:PKB], pc1[PKB-1:2] + (PKB-2)'(n), 2'b00};
      insb[i]  <= im_rdata[m];
      mq[i]    <= m;
      pd2[i]   <= ppd[m];
      b = pc1[3:2] + 2'(i);
      jalr2[i] <= pjalr[b];
      if (tz[i]) tk2[i] <= 1'b0; else tk2[i] <= ptko[i];
      br2[i]   <= pbr[b];
      lk2[i]   <= plk[b];
      rt2[i]   <= prt[b];
    end
    for (int n = 0; n < W; n++) begin
      pd_t d;
      d = predec(fin[n]);
      pfp[n] <= preflag(fin[n]); rdp[n] <= fin[n][11:7]; wep[n] <= d.we;
      rsap[n] <= d.u1 ? fin[n][19:15] : 5'd0;
      rsbp[n] <= d.u2 ? fin[n][24:20] : 5'd0;
    end
    npcs2  <= {pc1[31:PKB], pc1[PKB-1:2] + (PKB-2)'(n1.slot), 2'b00};
    nimm2  <= ni1[2] ? {{12{ni1[31]}}, ni1[19:12], ni1[20], ni1[30:21], 1'b0} : {{20{ni1[31]}}, ni1[7], ni1[30:25], ni1[11:8], 1'b0};   // jal / 分支
    njalr2 <= pjalr[nb1];
    nrt2   <= prt[nb1] && pjalr[nb1] && !plk[nb1];
  end

  logic [3:0][31:0]  tgtb, immb;
  logic [31:0]       ras [0:(1<<RASW)-1];
  logic [31:0]       ras_top;                   // 栈顶，单独放在寄存器里
  logic              any2;                      // 包里有要跳的
  logic [1:0]        s2, sb2;                   // 第几条跳走；它在哪个 bank
  logic [31:0]       ftgt;
  logic              link2, ret2;
  (* keep = "true" *) logic nsame;              // NLP 猜的目标是对的（只看它猜的那个位置）
  // 核对"npcs2 + nimm2 是不是等于 NLP 猜的目标"，不用算出和：每一位只看相邻两位（6 个输入，一级），再每 6 位一组相与（keep 固定分组）。
  // 猜的目标和 npcs2 都在 RAM 里（取指越界时 fault2 挡着），高位不用逐位比：只要立即数的高位和进位正好抵消
  logic [17:0]       nx;
  (* keep = "true" *) logic [2:0] ng;
  (* keep = "true" *) logic       nras;     // 是返回指令，栈顶和猜的一样
  always_comb begin
    logic [RAM_AW:0] c;                      // c[i]：第 i 位的进位（低位都相等时才对，不相等时反正结果是不等）
    c = '0;
    for (int i = 1; i < RAM_AW; i++) c[i+1] = (npcs2[i] & nimm2[i]) | ((npcs2[i] | nimm2[i]) & ~n2.tgt[i]);
    for (int i = 2; i < RAM_AW; i++) nx[i-2] = (npcs2[i] ^ nimm2[i] ^ n2.tgt[i]) == c[i];
    nx[16] = {nimm2[31], nimm2[19:18]} == {3{c[RAM_AW]}};      // 立即数的 [31:20] 都是符号位，RAM_AW = 18
    nx[17] = !nimm2[1];
    for (int k = 0; k < 3; k++) ng[k] = &nx[6*k +: 6];
  end
  assign nras  = ras_top[31:2] == n2.tgt[31:2];
  assign nsame = nrt2 ? nras : njalr2 || &ng;
  (* keep = "true" *) logic hs2;                 // NLP 猜了要跳，而且位置是对的
  assign hs2 = n2.hit && (tk2[0] ? n2.slot == 2'd0 : tk2[1] ? n2.slot == 2'd1 : tk2[2] ? n2.slot == 2'd2 : n2.slot == 2'd3);
  ovr6 u_osl (.rdq, .v2, .any2, .hs2, .nsame, .hit(n2.hit), .y(osl));
  always_comb begin
    for (int i = 0; i < 4; i++) begin
      if (insb[i][2])                          // jal / auipc（分支的 [2] 是 0）
        immb[i] = insb[i][3] ? {{12{insb[i][31]}}, insb[i][19:12], insb[i][20], insb[i][30:21], 1'b0} : {insb[i][31:12], 12'd0};
      else
        immb[i] = {{20{insb[i][31]}}, insb[i][7], insb[i][30:25], insb[i][11:8], 1'b0};
      tgtb[i]  = pcb[i] + immb[i];
    end
    any2 = |tk2;
    s2   = tk2[0] ? 2'd0 : tk2[1] ? 2'd1 : tk2[2] ? 2'd2 : 2'd3;
    sb2  = tail[1:0] + s2;
    link2 = lk2[s2] && !br2[s2];
    ret2  = rt2[s2] && jalr2[s2] && !lk2[s2];
    ftgt  = !jalr2[s2] ? tgtb[sb2] : ret2 ? ras_top : (n2.hit && n2.slot == s2) ? n2.tgt : pc2p16;
    npc2  = any2 ? ftgt : pc2p16;
    num2  = any2 ? {1'b0, s2} + 3'd1 : cnt2;
    ovr   = v2 && (any2 ? !(hs2 && nsame) : n2.hit);
    hist2n = any2 ? hist_push(hist2, pcb[sb2], ftgt) : hist2;
  end

  // 返回地址栈：猜错时只恢复指针。
  // 压栈的内容晚一拍写，这时如果后端改道（那个包作废了）就不写。栈顶在 rdq 的下一拍重新读出来，这时 F2 还没有新的包
  logic              rw_v;
  logic [RASW-1:0]   rw_a;
  logic [31:0]       rw_d, ras_q;
  assign ras_q = ras[ras_p - (rdq2 ? RASW'(1) : RASW'(2))];
  always_ff @(posedge clk) begin
    rw_v <= v2 && any2 && link2 && !rdq && !rst;
    rw_a <= ras_p;
    rw_d <= pcb[sb2] + 32'd4;
    if (rw_v && !rdq) ras[rw_a] <= rw_d;
    if (rst) ras_p <= '0;
    else if (rdq) begin if (!rdq3) ras_p <= r1q; else if (fixq) ras_p <= r3q; end
    else if (v2 && any2) begin
      if (link2) ras_p <= ras_p + 1'b1;
      else if (ret2) ras_p <= ras_p - 1'b1;
    end
    if (rdq2 || (v2 && any2 && ret2 && !link2)) ras_top <= ras_q;
    else if (v2 && any2 && link2) ras_top <= pcb[sb2] + 32'd4;
  end

  // NLP 更新：F2 改道时记住正确的结果；jalr 的目标由后端告诉它。都晚一拍写，那时才知道算不算数。
  // 后端有 jalr 猜错时一定同时改道，F2 的更新本来就作废，所以两个来源可以共用一份寄存器
  logic                    nw2, nw3;            // 上一拍 F2 / 后端要写
  logic [NLPW+NLPT-1:0]    nk;
  logic [NLPT+34-1:0]      nd;                  // {有效, 标签, slot, 0, 目标[31:2]}
  always_ff @(posedge clk) begin
    nw2 <= ovr && !rdq;
    nw3 <= nlp_sel;
    nk <= nlp_sel ? nlp_wkey : key2;
    nd <= nlp_sel ? {1'b1, nlp_wkey[NLPW +: NLPT], nlp_wslot, 1'b0, nlp_wtgt[31:2]}
                  : {any2, key2[NLPW +: NLPT], s2, 1'b0, ftgt[31:2]};
  end
  assign nwe = nw3 ? nlp_ok : (nw2 && !rdq);
  assign nwa = nk[NLPW-1:0];
  assign nwd = {nd[NLPT+33] && nd[29:RAM_AW-2] == RAM_BASE[31:RAM_AW], nd[NLPT+32:31], nd[RAM_AW-3:0]};

  // ================= FTQ =================
  logic [PKTW-1:0] pkt2;
  (* ram_style = "distributed" *) ftq_t ftq [0:(1<<PKTW)-1];
  logic            fw_v;
  logic [PKTW-1:0] fw_a;
  ftq_t            fw_d;
  always_ff @(posedge clk) begin
    if (rst) pkt2 <= '0;
    else if (v2) pkt2 <= pkt2 + 1'b1;
    // 晚一拍写：npc2 很晚才算出来，不让它再走一段到分布式 RAM。最早读它的是下下拍的 E1（F2 直接送窗口的分支），来得及
    fw_v <= v2; fw_a <= pkt2; fw_d <= '{hist: hist2, ras: ras_p, npc: npc2, key: key2};
    if (fw_v) ftq[fw_a] <= fw_d;
  end
  assign ftq_rd = ftq[ftq_ra];

  // ================= 取指缓冲 =================
  // 4 个 bank 的循环队列。F2 的包总是写进去；队列里的不够时窗口直接拿 F2 译码的结果，头指针同时跳过它们。
  // RAM 有 2 * FB_N 项：进了窗口、还没发射的指令仍然留在里面，发射时才读出不参加判断的那些字段。
  localparam int BW = FPW - 2;                  // bank 内地址
  fb_t  [3:0]         e2;
  uc_t  [3:0]         uc2;                      // F2 当拍译码，缓冲里存的是译码结果
  up_t  [3:0]         up2;
  logic [FPW-1:0]     wh;                       // 窗口里第 0 条的编号。窗口、队列里的指令编号是连着的
  logic [FBW:0]       tot;                      // 窗口和队列里一共几条
  logic [2*W:1]       tb;                       // tb[c]：至少 c 条（和 tot 一起更新，省得每次比较）。前 W 条在窗口里
  logic [3:0][BW-1:0] rap, rnp;                 // 每个 bank：最前面一条、它的下一条
  (* max_fanout = 60 *) logic [3:0][BW-1:0] wap;   // 窗口用的那条
  always_comb for (int i = 0; i < 4; i++)
    e2[i] = '{pc: pcb[i], insn: insb[i], tgt: tgtb[i], pred: ptk2[mq[i]], meta: tm[mq[i]], pkt: pkt2, fault: fault2, pd: pd2[i]};
  for (genvar i = 0; i < 4; i++) begin : g_dec
    dec_flags u_c (.f(preflag(insb[i])), .we(pd2[i].we), .rd(insb[i][11:7]), .rs1(insb[i][19:15] & {5{pd2[i].u1}}), .rs2(insb[i][24:20] & {5{pd2[i].u2}}), .c(uc2[i]));
    dec_rest  u_p (.e(e2[i]), .p(up2[i]));
  end
  for (genvar n = 0; n < W; n++) begin : g_decf
    dec_flags u_c (.f(pfp[n]), .we(wep[n]), .rd(rdp[n]), .rs1(rsap[n]), .rs2(rsbp[n]), .c(f_u[n]));
  end
  assign wbank = wh[1:0];
  // 下一拍窗口里有几条、队列里有几条、窗口后面的从哪里拿，都只看"一共至少有 c 条"
  (* keep = "true" *) logic [2:0] nv2;           // F2 这拍送来几条。单独算一份，不和取指那边共用扇出很大的网络
  (* keep = "true" *) logic [3*W:1] tc;
  assign nv2 = !v2n ? 3'd0 : tk2[0] ? 3'd1 : tk2[1] ? 3'd2 : tk2[2] ? 3'd3 : cnt2;
  always_comb begin
    logic [3*W:1] bx;
    for (int c = 1; c <= 3*W; c++) bx[c] = c <= 2*W ? tb[c <= 2*W ? c : 1] : tot >= (FBW+1)'(c);
    for (int c = 1; c <= 3*W; c++) begin
      tc[c] = bx[c];
      for (int m = 1; m <= 4; m++) if (nv2 == 3'(m)) tc[c] = c <= m ? 1'b1 : bx[c > m ? c - m : 1];
    end
  end
  assign th = tc;

  (* keep = "true" *) logic [W:0][3:0] adv_k;           // 发射 k 条时，哪些 bank 最前面的一条被拿走
  logic [3:0]         adv, wadv;
  up_t  [3:0]         pq;
  for (genvar b = 0; b < 4; b++) begin : g_fb
    // 存成普通位向量：Vivado 2019.2 会把 struct 数组做成寄存器（Synth 8-5858），不理会 ram_style
    (* ram_style = "distributed" *) logic [$bits(uc_t)-1:0] mc [0:(1<<BW)-1];
    (* ram_style = "distributed" *) logic [$bits(up_t)-1:0] mp [0:(1<<BW)-1];
    logic [BW-1:0] wa;
    logic          at0, at1;                    // 写的正好是最前面一条 / 它的下一条
    assign wa  = tail[FPW-1:2] + BW'(2'(b) < tail[1:0]);
    assign at0 = v2n && wa == rap[b];
    assign at1 = v2n && wa == rnp[b];
    always_ff @(posedge clk) if (v2) begin mc[wa] <= uc2[b]; mp[wa] <= up2[b]; end
    // 每个 bank 最前面一条单独放在寄存器里。发射条数很晚才知道，所以只让它控制时钟使能：
    // 拿走了就换成下一条，下一条正在写就直接取写的数据。
    // 使能不管"有没有这一条"：还没有的话换进来什么都行，等 F2 写它的那一拍（at0）会重新装。这样使能只和窗口的位置有关，都是寄存器出来的：
    // 发射条数到了 need 就要换（need = 0 是一定要换，4 是不换），最后直接看"各口能不能发"，正好一级
    logic [1:0] d;                              // 这个 bank 里的条目在窗口里（或者窗口后面）的第几个位置
    logic [2:0] need;
    (* keep = "true" *) logic       al;         // 一定要换
    (* keep = "true" *) logic [1:0] nd2;        // 要发射几条才换，0 = 不换
    logic       ce;
    assign d = 2'(b) - wh[1:0];
    always_comb begin
      need = 3'd4;
      for (int o = 0; o < 4; o++) if (d == 2'(o)) need = o >= W ? 3'(o - W + 1) : tb[o < W ? o + 1 : 1] ? 3'(o + 5 - W) : 3'd0;
      if (need > 3'(W)) need = 3'd4;
    end
    assign al  = at0 || need == 3'd0;
    assign nd2 = need[1:0];
    always_comb begin
      ce = al;
      for (int k = 1; k <= W; k++) if (nd2 == 2'(k) && &(g | ~(W'((1 << k) - 1)))) ce = 1'b1;
    end
    always_ff @(posedge clk) if (ce) q_u[b] <= (at0 || at1) ? uc2[b] : uc_t'(mc[rnp[b]]);
    assign pq[b] = up_t'(mp[wap[b]]);
    // 发射 k 条时，窗口再补上 wh + k .. wh + k + W - 1 里原来不在窗口的；这个 bank 里的那条是其中之一就要拿走
    always_comb for (int k = 0; k <= W; k++) begin
      adv_k[k][b] = 1'b0;
      for (int o = k; o < k + W; o++)
        if (2'(o) == 2'(2'(b) - wh[1:0]) && tc[o+1] && (o >= W || !tb[o < W ? o + 1 : 1])) adv_k[k][b] = 1'b1;
    end
    assign adv[b]  = adv_k[kn][b];
    always_comb begin                          // 这个 bank 里的那条在窗口的第 d 个位置，0..d 口都能发它才走
      wadv[b] = 1'b0;
      for (int d = 0; d < W; d++) if (2'(d) == 2'(2'(b) - wh[1:0])) wadv[b] = &(g | ~((W'(2) << d) - 1'b1));
    end
  end
  (* keep = "true", max_fanout = 40 *) logic [1:0] whp;      // = wh[1:0]。只用来选 win_p，要带动几百个选择器，单独放、多复制几份
  always_ff @(posedge clk) whp <= (rst || rdq) ? 2'd0 : wh[1:0] + 2'(kn);
  // 下标要先放进无符号的变量。不能写 pq[2'(i + 2)]：int 转换以后还是有符号的，2、3 变成 -2、-1，综合当成越界取 0，而 Verilator 不管符号，仿真看不出来
  logic [W-1:0][1:0] wpi;
  always_comb for (int i = 0; i < W; i++) begin wpi[i] = whp + 2'(i); win_p[i] = pq[wpi[i]]; end

  // 发射几条很晚才知道，所以先对每种可能各算一份，最后选。
  // keep 不能去掉：没有它，Vivado 会改成"先选发射几条、再做减法"，正好把晚到的信号放到最前面
  (* keep = "true" *) logic [W:0][FBW:0] tot_k;
  always_comb for (int k = 0; k <= W; k++) tot_k[k] = tot + (FBW+1)'(nv2) - (FBW+1)'(k);
  always_ff @(posedge clk) begin
    if (rst || rdq) begin
      tail <= '0; wh <= '0; tot <= '0; tb <= '0; rap <= '0; wap <= '0;
      for (int b = 0; b < 4; b++) rnp[b] <= BW'(1);
    end else begin
      tail <= tail + FPW'(nv2);
      wh   <= wh + FPW'(kn);
      tot  <= tot_k[kn];
      for (int c = 1; c <= 2*W; c++) for (int k = 0; k <= W; k++) if (kn == CW'(k)) tb[c] <= tc[c + k];
      for (int b = 0; b < 4; b++) begin
        if (adv[b])  begin rap[b] <= rnp[b]; rnp[b] <= rnp[b] + 1'b1; end
        if (wadv[b]) wap[b] <= wap[b] + 1'b1;
      end
    end
  end
  // 缓冲有空位才取。窗口没装满时队列一定是空的，所以"队列里有几条"可以用 tot - W 代替
  assign go = ({1'b0, tot} + (v1 ? 7'd4 : 7'd0) + (v2 ? 7'd4 : 7'd0)) <= 7'(FB_N - 4 + W);
endmodule

// 下面两个各是一个 6 输入的条件，保持层次：用在最晚的信号上，不让综合和别的逻辑共用中间结果（共用就会多一级）
(* keep_hierarchy = "yes" *)
module and6 (input logic [5:0] a, output logic y);
  assign y = &a;
endmodule
(* keep_hierarchy = "yes" *)
module ovr6 (input logic rdq, v2, any2, hs2, nsame, hit, output logic y);     // F2 要改道（和 ovr 一样），而且后端没有要改道
  assign y = !rdq && v2 && (any2 ? !(hs2 && nsame) : hit);
endmodule
