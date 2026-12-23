// CPU 核：顺序发射、每拍最多 W 条，RV32IM_Zicsr_Zifencei_Zba_Zbb_Zbs，M 模式
//
//   F0 F1 F2 │ IS │ E1 │ E2 │ E3 │ WB
//             发射  早期ALU 取数  晚期ALU 写寄存器
//             读寄存器 分支  乘法  晚期分支 提交
//             前递   地址        异常、改道
//
// 几条规则：
// 1. E1 到 WB 从不停顿，所有等待都发生在 IS。周期数不定的指令（除法、NICE、外设读）提交以后转成
//    "长指令"，记进 OITF（最多 4 条，编号叫 itag），结果回来时按 itag 写回；用到它的后续指令在 IS 等。
// 2. 每个发射口有两个 ALU。操作数在 IS 没准备好、但两拍以后能准备好的指令照常发射，到 E3 用晚期 ALU 算。
//    所以"取数 + 用这个数"可以同一拍发射。有些结果出来的那一拍不是谁都能拿到（省掉的都是最长、最挤的连线）：
//    E3 才算出来的（晚期 ALU、乘法）只给 E2 里等着晚算的指令，其他指令要等它进 WB；
//    load 的数据只给访存基址（只有 lw，RAM 出来 4 选 1 就行，不用对齐）、1 口的第一个操作数（lb、lh 不给，省掉符号扩展）、mul/mulh 等四条的第二个操作数，
//    其他指令改成晚算或者晚一拍；
//    移位量不接上一拍刚发射那一组的结果（等一拍），这样移位器的控制信号可以提前一拍算好。
// 3. store 在 E3 确定不会被取消以后进写缓冲，RAM 端口空闲时写进去；load 在 E2 从写缓冲前递。
// 4. 晚到的信号（ALU 的加法和移位、RAM 数据、分支比较、发射了几条）只过最后一两级选择，其余的选择信号都提前算好。
//    改这个文件时先看一条信号什么时候到，再决定放在哪一级。
// 5. 改道：E1（早期分支）、E3（晚期分支、异常等）比较出来以后先存一拍，下一拍（rdq、rdq3）才清流水线、换取指地址。
//    这一拍里 E1、E3 还留着错误路径上的指令，用 va1、va3 挡住它们的副作用。
// 6. 分支比较很晚，所以 E3 里"同组前面有没有改道"也晚一拍才用：store 进写缓冲、训练预测器、异常、外设读都先当成会提交，
//    下一拍（WB）发现同组前面改道了再撤销。写寄存器本来就在 WB，不受影响。
module core import rv_pkg::*; #(parameter logic [31:0] RESET_PC = RAM_BASE) (
  input  logic                    clk, rst,
  // 取指口：4 个 32 位 bank，同步读
  output logic [3:0][RAM_AW-5:0]  im_addr,
  input  logic [3:0][31:0]        im_rdata,
  // 数据口：每拍都读，同步出结果；字节写，写使能已经按地址分好 bank
  output logic [3:0][3:0]         dm_we,
  output logic [RAM_AW-3:0]       dm_addr,
  output logic [31:0]             dm_wdata,
  input  logic [3:0][31:0]        dm_q,        // 4 个 bank 各自读出来的，在核里选
  // 外设总线：req 保持到 ack
  output logic                    bus_req, bus_we,
  output logic [31:0]             bus_addr, bus_wdata,
  output logic [3:0]              bus_wstrb,
  input  logic                    bus_ack,
  input  logic [31:0]             bus_rdata,
  // NICE 协处理器：请求、响应、访存请求、访存响应四个通道
  output logic                    nice_req_valid,
  input  logic                    nice_req_ready,
  output logic [31:0]             nice_req_inst, nice_req_rs1, nice_req_rs2,
  output logic [ITAGW-1:0]        nice_req_itag,
  input  logic                    nice_rsp_valid,
  output logic                    nice_rsp_ready,
  input  logic [31:0]             nice_rsp_rdat,
  input  logic [ITAGW-1:0]        nice_rsp_itag,
  input  logic                    nice_mem_req_valid,
  output logic                    nice_mem_req_ready,
  input  logic [31:0]             nice_mem_req_addr, nice_mem_req_wdata,
  input  logic                    nice_mem_req_read,
  input  logic [3:0]              nice_mem_req_wmask,
  output logic                    nice_mem_rsp_valid,
  input  logic                    nice_mem_rsp_ready,
  output logic [31:0]             nice_mem_rsp_rdata,
  // 中断、时间
  input  logic                    msip, mtip, meip,
  input  logic [63:0]             mtime,
  // 仿真比对
  output trace_t [W-1:0]          trc,
  output logic                    trc_trap,
  output logic [31:0]             trc_trap_pc,
  output logic [5:0]              trc_trap_cause,
  output logic                    trc_lwb,
  output logic [4:0]              trc_lwb_rd,
  output logic [31:0]             trc_lwb_data
);
  localparam int NTAG = 1 << ITAGW;
  localparam int SBW  = $clog2(SB_N);
  localparam int LDP  = 1;                     // 只有这个口的第一个操作数能直接拿 load 的数据：IS 时拿 E2 的，晚取时拿同组 0 口的
  typedef struct packed {
    uop_t            u;
    logic            late;                    // 在 E3 算
    logic            lng;                     // 长指令（除法 / NICE）
    logic            n2;                      // 到 E2 末尾结果还拿不出来
    logic [3*W-1:0]  s1, s2;                  // 晚取的操作数从哪里拿（独热，全 0 = 不用晚取）：同组 E2 / 前一组 E3 / 前两组 WB
    logic [W-1:0]    p1, p2;                  // 发射时来源在 E3：它现在在 WB，进 E2 时从那里取（E3 才算出来的，发射时还拿不到）
    logic            gs, gh, gt;              // 结果是加减法 / 移位 / 比较（进 E3 以后只有晚期 ALU 算的才是 1）
    logic            im, iu, ib;              // 这一组的访存 / 乘法 / 分支和 jalr 在这个口。各自独热，不保证有效，只用来选数据
    logic [W-1:0]    dup;                     // 同组后面的哪些口写同一个寄存器
    logic [2:0]      bm;                      // 改道条件，见 redir_on
    logic [31:0]     a, b;                    // store 的 b 是要写的数据
    logic [31:0]     r;                       // 早期结果；访存指令是地址；异常是 tval。进 E3 以后，E3 才算出来的指令这里是 0
    logic            taken;
    // 下面几位在 E2 末尾算好，E3 直接用
    logic            kill;                    // 自己也不提交（异常）
    logic            jmis, mm;                // jalr 目标猜错；外设读
    logic [31:0]     rt;                      // 改道去哪里
  } ex_t;
  typedef struct packed { logic io; logic [31:2] a; logic [31:0] d; logic [3:0] m; } sb_t;

  logic [W-1:0]        win_v, v_e1, v_e2, v_e3, v_wb;
  uc_t  [W-1:0]        win;                   // 窗口里只放发射要用的字段
  up_t  [W-1:0]        win_p;                 // 其余字段，刚从取指缓冲的 RAM 读出来
  ex_t  [W-1:0]        is_x, e1, e2, e3;
  (* keep = "true" *) logic [W-1:0] g;         // 这个口自己能发（还要前面的口都能发才真的发）
  logic [W-1:0]        issue;                 // 一定是从 0 口开始连续的几个
  // 这拍发射了几条。晚，扇出又大，所以多算几份：计数和有效位用 kn，前端用 kn_f，窗口每个位置各用两份：指令 kn_w，来源 kn_s
  logic [CW-1:0]        kn, kn_f;
  logic [W-1:0][CW-1:0] kn_w, kn_s;
  logic [W-1:0][31:0]  r1, r2, r3, r3m, wb_d; // 各级各口的结果。r3 不含乘法（乘法晚到，单独前递），r3m 含
  logic [W-1:0][31:0]  s1o, s3o_nc;           // E1 / E3 加法器直接出来的
  logic [W-1:0]        ild2, mul3;            // E2 的结果是 load / E3 的结果是乘法
  logic [W-1:0]        eq1, lt1, t1, eq3, lt3, t3;     // 比较结果；t1、t3：这个口要改道
  logic [W-1:0]        wb_we;
  logic [W-1:0][4:0]   wb_rd;
  logic [31:0]         mul_y;
  // 改道
  logic                rdq, rdq3;             // 上一拍有改道；其中有 E3 的（比 E1 的老，听它的）
  logic [W-1:0]        x3q;                   // 上一拍 E3 的哪些口要改道。可能有几个，编号小的老，听最老的
  logic [31:0]         rd1_pc, p1q, rd_pc;    // E1 的目标；它打一拍；最后去哪里
  logic [W-1:0][31:0]  p3q;                   // E3 各口的目标，打过一拍
  logic [W-1:0]        va1, va3;              // E1 / E3 里真正有效的指令（v_e1、v_e3 里可能有上一拍改道以后的错误路径）
  assign va1  = v_e1 & {W{~rdq}};
  assign va3  = v_e3 & {W{~rdq3}};
  always_comb begin
    rd_pc = p1q;
    for (int i = W-1; i >= 0; i--) if (x3q[i]) rd_pc = p3q[i];
  end
  // 移位量（= b[4:0]）和方向要带动整个移位器，单独放一份寄存器，让综合按扇出多复制几份。rr：换算成循环右移几位
  (* max_fanout = 40 *) logic [W-1:0][4:0] sa1, sa3, rr1, rr3;
  (* max_fanout = 40 *) logic [W-1:0]      rt1, rt3;
  function automatic logic is_mem(input uop_t u);   is_mem  = u.is_load | u.is_store; endfunction
  // 改道条件 m：1xx = 比较结果和预测不符时改道（m[1] 选小于还是等于，m[0] = 要不要取反）；0xx = m[0] 直接决定。
  // 连比较结果正好 6 个输入，比较完只要一级
  function automatic logic redir_on(input logic v, input logic [2:0] m, input logic lt, input logic eq);
    redir_on = v & (m[2] ? ((m[1] ? lt : eq) ^ m[0]) : m[0]);
  endfunction
  // 按独热信号从各个口里选一个
  function automatic logic [31:0] pick(input logic [W-1:0] s, input logic [W-1:0][31:0] d);
    pick = '0;
    for (int j = 0; j < W; j++) pick = pick | ({32{s[j]}} & d[j]);
  endfunction
  // 最晚到的一路用编码选：0 = 不选，j + 1 = 第 j 口。连"其余的"正好 6 个输入，ALU 出来只过一级
  function automatic logic [W-1:0] onehot(input logic [1:0] e);     // 反过来
    for (int j = 0; j < W; j++) onehot[j] = e == 2'(j + 1);
  endfunction
  function automatic logic [1:0] enc(input logic [W-1:0] m);
    enc = '0;
    for (int j = 0; j < W; j++) if (m[j]) enc = enc | 2'(j + 1);
  endfunction
  function automatic logic [31:0] last_or(input logic [1:0] e, input logic [W-1:0][31:0] d, input logic [31:0] rest);
    last_or = rest;
    for (int j = 0; j < W; j++) if (e == 2'(j + 1)) last_or = rest | d[j];
  endfunction

  // ============================================================ 取指
  logic [3*W:1]        th;                    // th[c]：窗口、队列、F2 当拍的加起来至少有 c 条
  uc_t  [W-1:0]        f_u;
  uc_t  [3:0]          q_u;
  logic [1:0]          wbank;
  logic [PKTW-1:0]     fq_ra1;
  ftq_t                fq1, fq2, fq3;         // E1 按分支 / jalr 的包编号读出来，跟着它往后走
  logic                rd3_fix, nlp_sel, nlp_ok, upd_ok;
  hist_t               rd1_hist, rd3_hist;
  logic [RASW-1:0]     rd3_ras;
  bpupd_t              upd;
  logic [NLPW+NLPT-1:0] nlp_wkey;
  logic [1:0]          nlp_wslot;
  logic [31:0]         nlp_wtgt;
  ifu #(.RESET_PC(RESET_PC)) u_ifu (
    .clk, .rst, .im_addr, .im_rdata,
    .rdq, .rdq3, .rd_pc, .rd3_fix, .rd3_hist, .rd1_hist, .rd3_ras, .rd1_ras(fq1.ras),
    .ftq_ra(fq_ra1), .ftq_rd(fq1),
    .upd, .upd_ok, .nlp_sel, .nlp_ok, .nlp_wkey, .nlp_wslot, .nlp_wtgt, .th, .f_u, .q_u, .wbank, .win_p, .g, .kn(kn_f));

  // ============================================================ 发射窗口
  // W 条已经译码的指令。先把窗口、队列、F2 的指令接成一排（ext），再按"这拍发射了几条"（晚）整体移位，
  // 所以晚到的信号只过一级选择。补的时候先拿队列的、不够再接 F2 的，所以窗口没装满就说明队列一定是空的：
  // 窗口里的空位只会由 F2 的补，窗口后面的才要分队列和 F2（sx）。
  // rdq 那一拍清窗口，那一拍发射出来的都是错误路径上的，进 E1 时取消。
  logic                irq, conv;             // conv：把下一条指令换成中断
  logic                sys_fly, sys_q;        // E1..WB 里有 CSR 这类单独走的指令；上一拍在 WB
  logic [3:0]          sys_s;                 // 它在 E1、E2、E3、WB
  logic [5:0]          irq_cause, wcause;
  logic                wirq;                  // 窗口第 0 条是中断，原因在 wcause
  // 下面这些都是"先对每种可能算好，最后按发射条数选"：位置 j 下一拍放 ext[j + 发射条数]；名字带 _k 的是发射 k 条时的值。
  // keep 让综合保持这个顺序；它自己会为了省比较器改成"先选后算"，把最晚的信号放到最前面。用 keep 要注意两点：
  // 只能加在不重复的信号上，加在同一个信号的几个别名上，综合会插一串缓冲；
  // 算它和用它不能在同一个 always 里，不然用的地方直接代入表达式，keep 就落空了
  (* keep = "true" *) uc_t [2*W-1:0]       ext;
  logic [2*W-1:W][2:0]                     sx;         // ext[p] 是谁：0xx = 队列 bank xx 最前面的，1xx = F2 的第 xx 条
  (* keep = "true" *) logic [W:0][2*W-1:W][2:0] sx_k;
  (* keep = "true" *) logic [W:0][W-1:0]   wv_k;
  // 下一拍的操作数来源，在写窗口的同时就比较好：ext[p] 的每个源寄存器和前面的 ext、E1、E2、E3 里的指令比。
  // 发射 k 条以后，ext[q] 里 q < k 的进了 E1，q >= k 的还在窗口（可能同组），其余各级往后走一级。
  // "取最年轻的"分几步，免得这条路太长（从 ext 到寄存器正好 5 级）：一级里写同一个寄存器的几条，发射时就比好了（dup），
  // 只留最年轻的；级与级之间，来得及的在写窗口时排好（m2、m3），剩下的（a1、o4）留到 IS。
  // "拿不拿得到"不排新旧：老的那条拿不到、年轻的又写了一遍时会白等一拍，这种情况几乎没有（CoreMark 一拍不差）。
  typedef struct packed {
    logic [W-1:0] mg;                          // 同组里写它的。可能有两位，编号大的年轻
    logic         a1;                          // 刚发射的那一组（现在在 E1）里有写它的，下面几个都不算
    logic [1:0]   es;                          //   在哪个口：0 = 没有，j + 1 = 第 j 口
    logic [W-1:0] m2, m3, m4;                  // 由 E2（不含 load）、E3、WB 的第几口写，每级最多一位
    logic         ld;                          // 由 E2 的 load 写
    logic         o4, a4;                      // E2、E3 里有写它的，m4 不算；WB 里有写它的。都没有就用寄存器堆的
    logic         n1, n2;                      // IS 末尾拿不到：因为刚发射的那一组 / 更前面的（等长指令另算，见 tmq）。同组的看 mg
    logic         nl;                          // 不能晚取，并且同组里没有写它的：n1、n2 都没有才能发
    logic [1:0]   yc;                          // 同组里有写它的：0 = 没有，j + 1 = 第 j 条（晚取），3 = 有，但是不能晚取
  } src_t;
  src_t [W-1:0][1:0]         sr;               // 窗口里每条指令两个源操作数
  // 寄存器号分两半比，各一级：低 3 位（l 开头，下面每种比较都用），高 2 位连同"算不算数"（h、j 开头）。
  // "由第 i 条写"是两半相与；"有没有一条写它"直接是几对的与或，不等先算出每一条，少一级
  (* keep = "true" *) logic [2*W-1:0][1:0][W-1:1] mgl, mgh, mg_d; // ext[p] 的第 s 个源由它前面第 d 条写
  (* keep = "true" *) logic [2*W-1:0][1:0][W-1:0] lw, l1, l2, l3x;  // 和窗口、E1、E2、E3 的第 i 条
  (* keep = "true" *) logic [2*W-1:0][1:0][W-1:0] h1, h2, h3;     // 算数 = 要写寄存器，同组后面没有再写同一个的
  (* keep = "true" *) logic [2*W-1:0][1:0][W-1:0] j1, j2;         // 算数 = 同上，并且它到时候还拿不到
  (* keep = "true" *) logic [2*W-1:0][W-1:0]      jc;             // 同 j1，第一个操作数、在 0、2 口时
  (* keep = "true" *) logic [2*W-1:0][1:0]        q1, q2, ya4, b1, b2;    // E1、E2、E3 里有写它的；E1、E2 里有写它的、到时候还拿不到
  (* keep = "true" *) logic [2*W-1:0]             bc;             // 同 b1，第一个操作数、在 0、2 口时
  (* keep = "true" *) logic [2*W-1:0][1:0][W-1:0] mw, y3;         // 由窗口、E3 的第 i 条写
  (* keep = "true" *) logic [2*W-1:0][1:0][W-1:0] zw;             // 由窗口的第 i 条写，并且它到时候还拿不到
  // E1 第 i 口的结果，ext[p] 的第二个操作数 / 第一个操作数（在 0、2 口时）下一拍拿不到
  (* keep = "true" *) logic [2*W-1:0][W-1:0]      xb, xc;
  logic [W-1:0]                                   xa, xl, xg, xh; // E1 第 i 口：下一拍末尾拿不到；是 load；要符号扩展（lb、lh）；不是 lw
  logic [W-1:0]                                   xw, xs;         // 窗口第 i 条：发射以后下一拍末尾拿不到；不能当基址
  (* keep = "true" *) logic [2*W-1:0][W-1:0]      xm;             // 窗口第 i 条发射以后，ext[p] 的第一个操作数拿不到
  (* keep = "true" *) logic [W-1:0]               x2;             // E2 第 i 口要写寄存器，但是到 E3 才算出来
  (* keep = "true" *) logic [2*W-1:0][1:0]        ylx;            // sr 里的 ld
  (* keep = "true" *) logic [2*W-1:0][1:0][W-1:0] y1n, y2g;       // sr 里的 m2、m3
  logic [W-1:0][1:0]                              o4n, n2n, a1n, n1n;     // 按发射条数选好的 sr 的 o4、n2、a1、n1、es（kor：最后一级是 LUT 加 F7）
  logic [W-1:0][1:0][1:0]                         esn;
  (* keep = "true" *) logic [W:0][W-1:0][1:0][1:0]   yc_k;        // sr 里的 yc、nl
  (* keep = "true" *) logic [W:0][W-1:0][1:0]        nl_k;
  (* keep = "true" *) logic [2*W-1:0][W-1:1]         wdx;         // ext[p] 和它后面第 d 条写同一个寄存器
  (* keep = "true" *) logic [2*W-1:0][W-1:1]         hbx;         // ext[p] 放在窗口第 j 个位置时，不能和前面 j 条同组发射
  logic [W-1:0]                                      hb;          // 窗口第 i 条不能和前面的同组
  logic [W-1:0]                                      alA;         // 窗口第 i 条是 ALU 指令，而且操作数都不靠同组前面的
  (* keep = "true" *) logic [2*W-1:0][W-1:0][1:0]    alx;         // 两半相与：[0] 第一个操作数，[1] 第二个操作数、是 ALU 指令
  logic [W-1:0]                                      aln;
  logic                      lgx;              // 窗口第 0 条是长指令
  logic [W-1:0]              e1ld;             // E1 里的指令是 load
  logic [W-1:0]              w1, w2, w3;       // 各级要写寄存器、并且同组后面没有再写同一个的口
  // 老的来源被年轻的盖掉，和源寄存器是谁无关：E2 第 i 条被盖掉 = E1 里有一条写同一个寄存器。所以前一拍就比好，y2g 不用等 y1，少一级
  logic [W-1:0][W-1:0]       k21;              // [j][i]：E1 第 j 条写的正是 E2 第 i 条写的寄存器（E1 那条有没有效另看）
  (* keep = "true" *) logic [W-1:0] w1n, w2g;  // w1 里不是 load 的；w2 里没被 E1 盖掉的
  logic [4:0]                lrd1;             // E1 里那条 load 写哪个寄存器：每组最多一条访存，所以就是窗口里第一条 load
  (* keep = "true" *) logic  w1l;              // E1 里有 load 要写寄存器
  // 长指令只从 0 口发射。它的结果没写回之前，要读、要写同一个寄存器的都等着
  logic [4:0]                lr0;              // 窗口第 0 条写哪个寄存器
  (* keep = "true" *) logic [W:0] l0_k;        // 发射 k 条时它发射了，并且要写寄存器
  logic [2:0][4:0]           lrq;              // E1、E2、E3 里的长指令写哪个寄存器
  logic [2:0]                lvq;              // E1、E2、E3 里有要写寄存器的长指令（被取消的也算上，见 nice_out 的说明）
  logic [NTAG-1:0]           ot_v, ot_we, ot_nice;     // 长指令跟踪表
  logic [NTAG-1:0][4:0]      ot_rd;
  logic                      long3;
  uop_t                      l3;               // E3 的长指令
  // 源、目的寄存器和每条在途的长指令比较（表里 NTAG 项，再加 E1、E2、E3 里各一条），也在写窗口时提前做，IS 只剩"与或"
  logic [NTAG-1:0]           ot_b;             // 这一项挡着用它的指令（写回以后多挡一拍）
  logic [NTAG+2:0][4:0]      lgr;              // 下一拍它们各写哪个寄存器
  (* keep = "true" *) logic [2*W-1:0][NTAG+2:0] tmx;
  logic [W-1:0][NTAG+2:0]    tmq;
  always_comb begin
    // 空着的项用 E3 里那条长指令的：它这拍如果提交，就登记进其中一个空项；其余空项比出什么都不算数
    for (int t = 0; t < NTAG; t++) lgr[t] = ot_v[t] ? ot_rd[t] : lrq[2];
    lgr[NTAG] = lr0; lgr[NTAG+1] = lrq[0]; lgr[NTAG+2] = lrq[1];
    // 只比低 3 位：比错了只是多等长指令几拍，不会算错；长指令很少，CoreMark 里一条也没有。省一级逻辑和一半的比较器
    for (int p = 0; p < 2*W; p++) for (int t = 0; t < NTAG + 3; t++)
      tmx[p][t] = ext[p].rs1[2:0] == lgr[t][2:0] || ext[p].rs2[2:0] == lgr[t][2:0] || (ext[p].rd_we && ext[p].rd[2:0] == lgr[t][2:0]);
  end
  function automatic logic wr_same(input logic we, input logic [4:0] rd, input logic [4:0] x);   // 写的正是 x（x = 0 表示不读，rd = 0 时 we 一定是 0）
    wr_same = we && rd == x;
  endfunction
  logic [W-1:0][W-1:0] wdup;                   // 窗口里第 i、j 条（i < j）写同一个寄存器（写窗口时就比好）
  assign lr0 = win[0].rd;
  always_comb begin
    l0_k = '0;
    for (int i = 0; i < W; i++) begin
      w1[i] = v_e1[i] && e1[i].u.rd_we && !(|(e1[i].dup & v_e1));
      w2[i] = v_e2[i] && e2[i].u.rd_we && !(|(e2[i].dup & v_e2));
      w3[i] = v_e3[i] && e3[i].u.rd_we && !(|(e3[i].dup & v_e3));
      e1ld[i] = e1[i].u.is_load;
      w1n[i]  = w1[i] && !e1ld[i];
      xs[i]  = win[i].rd_we && win[i].nsm;
      xa[i]  = w1[i] && e1[i].n2;
      xl[i]  = w1[i] && e1ld[i];
      xg[i]  = e1[i].u.f3[2:1] == 2'b00;
      xh[i]  = e1[i].u.f3[1:0] != 2'd2;
      xw[i]  = win[i].rd_we && (win[i].lng || win[i].is_mul || win[i].mem
            || ((win[i].is_alu || win[i].is_br) && (|{sr[i][0].mg, sr[i][0].n1, sr[i][0].n2, sr[i][1].mg, sr[i][1].n1, sr[i][1].n2})));
    end
    for (int i = 0; i < W; i++) begin
      w2g[i] = w2[i];
      for (int j = 0; j < W; j++) if (k21[j][i] && v_e1[j]) w2g[i] = 1'b0;
    end
    w1l = |(w1 & e1ld);
    for (int k = 1; k <= W; k++) l0_k[k] = lgx && win[0].rd_we;
  end
  assign lgx = win[0].lng;
  for (genvar i = 0; i < W; i++) begin : g_x2 assign x2[i] = w2[i] && (e2[i].u.is_mul || e2[i].late); end
  for (genvar p = 0; p < 2*W; p++) begin : g_src
    assign xm[p]  = xw | (xs & {W{ext[p].mem}});             // 当拍的结果只有加法器直接出来的能当访存基址
    assign xb[p]  = xa | (xl & {W{!ext[p].m2}});             // load 的数据不给第二个操作数，乘法除外
    assign xc[p]  = xa | (xl & ({W{!ext[p].mem}} | xh));     // load 的数据不给 0、2 口的第一个操作数，访存除外（基址另有一份，只接 lw 的）
    for (genvar i = 0; i < W; i++) begin : g_jc assign jc[p][i] = e1[i].u.rd[4:3] == ext[p].rs1[4:3] && xc[p][i]; end
    assign bc[p] = |(l1[p][0] & jc[p]);
    for (genvar s = 0; s < 2; s++) begin : g_s
      logic [4:0] rs;
      (* keep = "true" *) logic ll;            // 和 E1 那条 load 写的低 3 位相同
      assign rs = s == 0 ? ext[p].rs1 : ext[p].rs2;
      for (genvar d = 1; d < W; d++) begin : g_d
        if (p >= d) begin : g_y
          assign mgl[p][s][d]  = ext[p-d].rd[2:0] == rs[2:0];
          assign mgh[p][s][d]  = ext[p-d].rd[4:3] == rs[4:3] && ext[p-d].rd_we;
          assign mg_d[p][s][d] = mgl[p][s][d] && ext[p-d].rd[4:3] == rs[4:3] && ext[p-d].rd_we;
        end else begin : g_n assign mgl[p][s][d] = 1'b0; assign mgh[p][s][d] = 1'b0; assign mg_d[p][s][d] = 1'b0; end
      end
      for (genvar i = 0; i < W; i++) begin : g_i
        if (i < p) begin : g_w
          assign lw[p][s][i] = win[i].rd[2:0] == rs[2:0];
          assign mw[p][s][i] = lw[p][s][i] && win[i].rd[4:3] == rs[4:3] && win[i].rd_we;
          assign zw[p][s][i] = lw[p][s][i] && win[i].rd[4:3] == rs[4:3] && (s == 0 ? xm[p][i] : xw[i]);
        end else begin : g_nw assign lw[p][s][i] = 1'b0; assign mw[p][s][i] = 1'b0; assign zw[p][s][i] = 1'b0; end
        assign l1[p][s][i]  = e1[i].u.rd[2:0] == rs[2:0];
        assign l2[p][s][i]  = e2[i].u.rd[2:0] == rs[2:0];
        assign l3x[p][s][i] = e3[i].u.rd[2:0] == rs[2:0];
        assign h1[p][s][i]  = e1[i].u.rd[4:3] == rs[4:3] && w1[i];
        assign h2[p][s][i]  = e2[i].u.rd[4:3] == rs[4:3] && w2[i];
        assign h3[p][s][i]  = e3[i].u.rd[4:3] == rs[4:3] && w3[i];
        assign j1[p][s][i]  = e1[i].u.rd[4:3] == rs[4:3] && (s == 0 ? xa[i] || (xl[i] && (ext[p].mem ? xh[i] : xg[i])) : xb[p][i]);
        assign j2[p][s][i]  = e2[i].u.rd[4:3] == rs[4:3] && x2[i];
        assign y3[p][s][i]  = l3x[p][s][i] && e3[i].u.rd[4:3] == rs[4:3] && w3[i];
        assign y1n[p][s][i] = l1[p][s][i] && e1[i].u.rd[4:3] == rs[4:3] && w1n[i];
        assign y2g[p][s][i] = l2[p][s][i] && e2[i].u.rd[4:3] == rs[4:3] && w2g[i];
      end
      assign ll = lrd1[2:0] == rs[2:0];
      assign ylx[p][s] = ll && lrd1[4:3] == rs[4:3] && w1l;
      assign q1[p][s]  = |(l1[p][s] & h1[p][s]);
      assign q2[p][s]  = |(l2[p][s] & h2[p][s]);
      assign ya4[p][s] = |(l3x[p][s] & h3[p][s]);
      assign b1[p][s]  = |(l1[p][s] & j1[p][s]);
      assign b2[p][s]  = |(l2[p][s] & j2[p][s]);
    end
  end
  // 按发射条数选：窗口的第 j 个位置，发射 k 条时放进来的是 ext[j + k]，窗口里编号小于 k 的刚发射、进了 E1
  for (genvar j = 0; j < W; j++) begin : g_kj
    logic [3:0][1:0] dal;
    for (genvar k = 0; k < 4; k++) begin : g_al assign dal[k] = alx[j + (k > W ? W : k)][j]; end       // W = 2 时 k = 3 不会出现
    kor #(.N(2), .AND(1)) u_al (.k(kn_w[j]), .d(dal), .y(aln[j]));
    for (genvar s = 0; s < 2; s++) begin : g_s
      logic [3:0][1:0] d4, d2;
      logic [3:0][2:0] da, dn;
      (* keep = "true" *) logic e00, e01, e11;
      for (genvar k = 0; k < 4; k++) begin : g_k
        localparam int P = j + (k > W ? W : k);
        assign d4[k] = {q1[P][s], q2[P][s]};
        if (s == 0 && j != LDP) begin : g_c assign d2[k] = {bc[P], b2[P][0]}; end
        else                    begin : g_b assign d2[k] = {b1[P][s], b2[P][s]}; end
        for (genvar i = 0; i < 3; i++) begin : g_i
          if (i < k && i < W) begin : g_y assign da[k][i] = mw[P][s][i]; assign dn[k][i] = zw[P][s][i]; end
          else                begin : g_n assign da[k][i] = 1'b0;        assign dn[k][i] = 1'b0; end
        end
      end
      kor #(.N(2)) u_o4 (.k(kn_s[j]), .d(d4), .y(o4n[j][s]));
      kor #(.N(2)) u_n2 (.k(kn_s[j]), .d(d2), .y(n2n[j][s]));
      kor #(.N(3)) u_a1 (.k(kn_w[j]), .d(da), .y(a1n[j][s]));      // 用另一份：它的一半和下面 es[0] 的相同，共用的话一个 LUT 接不了两个 F7
      kor #(.N(3)) u_n1 (.k(kn_s[j]), .d(dn), .y(n1n[j][s]));
      // 刚发射的那组里哪个口写它：编号大的年轻，盖掉前面的。0 = 没有，i + 1 = 第 i 口
      assign e00 = kn_s[j][0] && da[1][0];
      assign e01 = kn_s[j][0] ? da[3][2] || (da[3][0] && !da[3][1]) : da[2][0] && !da[2][1];
      assign e11 = kn_s[j][0] ? da[3][2] || da[3][1] : da[2][1];
      mux2f u_e0 (.a0(e00),  .a1(e01), .s(kn_s[j][1]), .y(esn[j][s][0]));
      assign esn[j][s][1] = kn_s[j][1] && e11;
    end
  end
  always_comb begin
    logic l;
    yc_k = '0; nl_k = '0; alx = '0; l = 1'b0;
    for (int p = 0; p < 2*W; p++) for (int j = 0; j < W; j++) begin
      alx[p][j] = {ext[p].is_alu, 1'b1};
      for (int s = 0; s < 2; s++) for (int d = 1; d <= j; d++) if (mgl[p][s][d] && mgh[p][s][d]) alx[p][j][s] = 1'b0;
    end
    for (int k = 0; k <= W; k++) for (int j = 0; j < W; j++) if (j + k < 2*W) for (int s = 0; s < 2; s++) begin
      // 能不能晚取。三发时最后一个口的晚期 ALU 没有移位器
      l = (W == 3 && j == W-1) ? ext[j + k].ls || (s == 1 && ext[j + k].is_store) : s == 0 ? ext[j + k].la : ext[j + k].lb;
      nl_k[k][j][s] = !l;
      for (int d = W-1; d >= 1; d--) if (d <= j && mgl[j + k][s][d] && mgh[j + k][s][d]) begin nl_k[k][j][s] = 1'b0; yc_k[k][j][s] = l ? 2'(j - d + 1) : 2'd3; end     // 近的盖掉远的
    end
  end
  assign conv = irq && !sys_fly && !sys_q && !(win_v[0] && win[0].is_sys);
  for (genvar p = 0; p < 2*W; p++) begin : g_ext
    uc_t x;
    // 窗口里有 n <= p 条时第 p 个位置是空的，它是 F2 的第 p - n 条
    if (p == 0) begin : g_w0
      assign x = win_v[0] ? win[0] : f_u[0];
    end else if (p == 1) begin : g_w1
      assign x = win_v[1] ? win[1] : win_v[0] ? f_u[0] : f_u[1];
    end else if (p < W) begin : g_w2           // 两个 LUT 加一个 F7
      assign x = win_v[1] ? (win_v[p] ? win[p] : f_u[0]) : (win_v[0] ? f_u[1] : f_u[p]);
    end else begin : g_q                       // 8 选 1，正好用一个 F7 选择器
      uc_t [7:0] d;
      always_comb begin
        d = '0;
        for (int b = 0; b < 4; b++) d[b] = q_u[b];
        for (int n = 0; n < W; n++) d[4+n] = f_u[n];
      end
      assign x = d[sx[p]];
    end
    assign ext[p] = x;
  end
  always_comb begin
    for (int k = 0; k <= W; k++) begin                      // 假设发射 k 条，还剩 th - k 条：先填窗口，再是窗口后面的
      for (int j = 0; j < W; j++) wv_k[k][j] = th[k + j + 1];
      for (int i = 0; i < W; i++) begin                     // 下一拍的位置 W + i。不在窗口和队列里，就是 F2 的：剩 c 条时是第 W + i - c 条
        sx_k[k][W+i] = 3'd4;
        for (int f = W-1; f >= 0; f--) if (th[k + W + i - f]) sx_k[k][W+i] = {1'b1, 2'(f)};
        if (th[k + W + i + 1]) sx_k[k][W+i] = {1'b0, 2'(wbank + 2'(k + W + i))};      // 位置 p 的编号是 wh + p，在队列里就是它那个 bank 最前面的一条
      end
    end
    for (int p = 0; p < 2*W; p++) for (int d = 1; d < W; d++)
      wdx[p][d] = p + d < 2*W && ext[p + d < 2*W ? p + d : 0].rd_we && wr_same(ext[p].rd_we, ext[p].rd, ext[p + d < 2*W ? p + d : 0].rd);
  end
  for (genvar p = 0; p < 2*W; p++) begin : g_hbp for (genvar j = 1; j < W; j++) begin : g_hb
    logic [W-1:0] c;                           // 和前面第 d 条冲突
    assign c[0] = ext[p].p0;
    for (genvar d = 1; d < W; d++) begin : g_d
      if (d <= j && p >= d) begin : g_y
        // 前面是单独走的、长指令：后面什么都不能跟；访存、乘法、分支和跳转每组各一条
        assign c[d] = ext[p-d].is_sys || ext[p-d].lng || (ext[p].mem && ext[p-d].mem) || (ext[p].is_mul && ext[p-d].is_mul) || (ext[p].brj && ext[p-d].brj);
      end else begin : g_n assign c[d] = 1'b0; end
    end
    assign hbx[p][j] = |c;
  end end
  always_ff @(posedge clk) begin
    win_v <= (rst || rdq) ? '0 : wv_k[kn];
    sx <= sx_k[kn];
    for (int j = 0; j < W; j++) for (int k = W; k >= 0; k--) if (k == W || kn_w[j] == CW'(k)) begin
      win[j] <= ext[j + k]; tmq[j] <= tmx[j + k];
      for (int i = 0; i < W; i++) wdup[j][i] <= i > j && wdx[j + k][i > j ? i - j : 1];
      hb[j] <= j > 0 && hbx[j + k][j > 0 ? j : 1];
    end
    for (int j = 0; j < W; j++) for (int k = W; k >= 0; k--) if (k == W || kn_s[j] == CW'(k)) begin
      for (int s = 0; s < 2; s++) begin
        sr[j][s].nl <= nl_k[k][j][s];    sr[j][s].yc <= yc_k[k][j][s];
        sr[j][s].m2 <= y1n[j + k][s];    sr[j][s].ld <= ylx[j + k][s];  sr[j][s].m3 <= y2g[j + k][s];
        sr[j][s].m4 <= y3[j + k][s];     sr[j][s].a4 <= ya4[j + k][s];
        for (int i = 0; i < W; i++) sr[j][s].mg[i] <= i < j && mg_d[j + k][s][i < j ? j - i : 1];
      end
    end
    alA <= aln;
    for (int j = 0; j < W; j++) for (int s = 0; s < 2; s++) begin
      sr[j][s].n1 <= n1n[j][s]; sr[j][s].n2 <= n2n[j][s]; sr[j][s].a1 <= a1n[j][s]; sr[j][s].es <= esn[j][s]; sr[j][s].o4 <= o4n[j][s];
    end
    for (int j = 0; j < W; j++) for (int i = 0; i < W; i++) k21[j][i] <= win[j].rd_we && win[j].rd == e1[i].u.rd;
    lrd1 <= win[W-1].rd;
    for (int i = W-2; i >= 0; i--) if (win[i].is_load) lrd1 <= win[i].rd;
    lrq <= {lrq[1:0], lr0}; lvq <= rst ? '0 : {lvq[1:0], l0_k[kn] && !rdq};
    if (conv) begin                                         // 换成中断：什么都不做的一条指令，带异常标记（wirq）
      win[0] <= '0; win[0].is_alu <= 1'b1; win[0].b_imm <= 1'b1;
      sr[0] <= '0; tmq[0] <= '0; wdup[0] <= '0; alA[0] <= 1'b1; wcause <= irq_cause;
    end
    wirq <= conv || (wirq && win_v[0] && kn == 0);
  end

  // ============================================================ IS：发射判断、读寄存器、前递
  logic [2*W-1:0][4:0]  rf_ra;
  logic [2*W-1:0][31:0] rf_rd;
  logic [W-1:0]         rf_we;
  logic [W-1:0][4:0]    rf_wa;
  logic [W-1:0][31:0]   rf_wd;
  logic [2*W-1:0]       rf_en;                 // 用寄存器堆的；不用时读出来是 0
  logic [W-1:0]         rfb_en;                // 同 rf_en，只在这个口是访存基址用的那个口时才是 1
  logic [W-1:0][31:0]   rfb;
  regfile u_rf (.clk, .we(rf_we), .wa(rf_wa), .wd(rf_wd), .ra(rf_ra), .en(rf_en), .rd(rf_rd), .enb(rfb_en), .rdb(rfb));

  logic                 drained, lwb_v, nice_out, div_out, sb_room, tag_room;
  logic                 lwb_we, lwb_q;        // 要不要写寄存器；它在 WB
  logic [4:0]           lwb_rd;
  logic                 lwb_wr;               // 长指令的结果这拍写回（进 WB，下一拍写寄存器堆）
  logic [31:0]          lwb_d;
  logic [31:0]          mtvec, mepc;
  logic [W-1:0][1:0]    ngl;                  // 同组后面的指令拿它的结果当第 s 个操作数时，到 E2 末尾也拿不到
  (* keep = "true" *) logic [W-1:0]      nk;   // 有操作数不够：不能晚取，来源又不在同组
  (* keep = "true" *) logic [W-1:0][1:0] ok;   // 第 s 个操作数在同组里的来源来得及
  // 阻碍分成几组再合并（keep 固定分组）：hb = 和同组前面的冲突（写窗口时就算好）；
  // bl = 要等长指令、没有指令、前面有单独走的、操作数不够；bm = 访存的资源、移位量；bs = 单独走的、长指令的资源、写口
  (* keep = "true" *) logic [W-1:0] bl, bm, bs;
  for (genvar i = 0; i < W; i++) begin : g_hz
    assign nk[i] = (sr[i][0].nl && (sr[i][0].n1 || sr[i][0].n2)) || (sr[i][1].nl && (sr[i][1].n1 || sr[i][1].n2));
    assign bl[i] = |({lvq, ot_b} & tmq[i]) || !win_v[i] || sys_fly || nk[i];
    assign bm[i] = (win[i].is_load && nice_out) || (win[i].is_store && (nice_out || !sb_room))
                || (win[i].shr && sr[i][1].a1);        // 移位量由刚发射的那一组算：等一拍，这样移位器的控制信号都能提前一拍算好
    assign bs[i] = (i == 0 && ((lgx && !tag_room) || (win[i].is_div && div_out) || (win[i].is_sys && !drained)))        // 长指令、单独走的在别的口已经算在 hb 里
                || (i == W-1 && lwb_v);        // 给长指令的结果留出写口
    assign g[i]  = ok[i][0] && ok[i][1] && !(bl[i] || hb[i] || bm[i] || bs[i]);
    assign issue[i] = &(g | ~((W'(2) << i) - 1'b1));                          // 0..i 口都能发
  end
  always_comb begin
    for (int i = 0; i < W; i++) for (int s = 0; s < 2; s++)
      ngl[i][s] = !((s == 0 && win[i].is_load) || win[i].jr || (alA[i] && !(|{sr[i][0].n1, sr[i][0].n2, sr[i][1].n1, sr[i][1].n2})));
    for (int i = 0; i < W; i++) for (int s = 0; s < 2; s++) begin
      ok[i][s] = sr[i][s].yc == 2'd0;
      for (int j = 0; j < i; j++) if (sr[i][s].yc == 2'(j + 1)) ok[i][s] = !ngl[j][i == LDP ? s : 1];      // 只有 1 口的第一个操作数能拿 load 的
    end
  end
  for (genvar b = 0; b < CW; b++) begin : g_kn
    cnt_bit #(.W(W), .B(b)) u_c (.g, .o(kn[b]));
    cnt_bit #(.W(W), .B(b)) u_f (.g, .o(kn_f[b]));
    for (genvar j = 0; j < W; j++) begin : g_w
      cnt_bit #(.W(W), .B(b)) u_w (.g, .o(kn_w[j][b]));
      cnt_bit #(.W(W), .B(b)) u_s (.g, .o(kn_s[j][b]));
    end
  end

  // 操作数 = 每个来源"与"上各自的选择信号，再全部相或，越晚到的越靠后：
  //   nrf：各级寄存器里的  →  再并上寄存器堆、立即数  →  rest：再并上 load 的数据（ld_or，只有 1 口的第一个操作数有这一步）  →  最后并上 ALU 当拍的结果
  logic [2:0]  f31, f32, f33;                  // E1 / E2 / E3 里那条访存的 funct3
  ldbus_t      ldb, ldc;                       // E2 里那条 load 的数据（内容一样，RAM 来的那部分各选各的）
  logic [W-1:0][31:0] e3r, e3x;                // 进 E3 时就有的结果（E3 才算的是 0）；同左，但 load 的也是 0（它在 ldr3 里）
  logic [W-1:0]       isl3;                    // E3 的结果是 load 的数据
  (* extract_reset = "no" *) logic [31:0] ldr3;        // 就是它（每组最多一条 load）
  logic [W-1:0][1:0][31:0] val;
  logic [W-1:0][4:0]  shn;                     // 移位量（不含当拍 ALU 的结果）
  logic [W-1:0][1:0][3*W-1:0] late_s;          // 晚取的话从哪里拿
  logic [W-1:0][1:0][W-1:0]   wb_s;            // 来源在 E3：下一拍从 WB 拿
  logic [W-1:0][1:0]  lds, l3s, nes;           // 来源是 E2 / E3 里的 load；要晚取
  logic [W-1:0][31:0] nrf;                     // 各口第一个操作数里，不是寄存器堆、不是 load、也不是 ALU 当拍结果的部分
  for (genvar i = 0; i < W; i++) begin : g_is
    for (genvar s = 0; s < 2; s++) begin : g_s
      logic [W-1:0] mg;
      logic         na1, ne;                   // ne：发射时拿不到，要晚取
      (* keep = "true" *) logic [1:0]  es;     // 不固定的话，综合会拆回独热，最后一级就要两个 LUT
      // 固定分级：每个来源先各自选好（一级），再并起来（一级）
      (* keep = "true" *) logic [31:0] nr, rest, pr, pe, pw;
      assign na1 = !sr[i][s].a1;
      assign es  = sr[i][s].es;
      always_comb for (int j = 0; j < W; j++) mg[j] = sr[i][s].mg[j] && !(|(sr[i][s].mg >> (j + 1)));
      // 晚取的话从哪里拿：E2 现在的那条到时候在 WB（包括 load），E1 的在 E3。
      // load 在哪个口要连有效位一起看：没发射的口上也可能停着一条 load，而那个口的 WB 寄存器会借给长指令写回
      assign ne = |{mg, sr[i][s].n1, sr[i][s].n2};
      assign nes[i][s] = ne;
      assign late_s[i][s] = !ne ? '0 : |mg ? (3*W)'(mg)
                          : {(sr[i][s].m2 | (ild2 & v_e2 & {W{sr[i][s].ld}})) & {W{na1}}, onehot(es), {W{1'b0}}};
      assign wb_s[i][s] = sr[i][s].m3 & {W{na1}};
      assign lds[i][s] = sr[i][s].ld && na1;
      assign l3s[i][s] = |(sr[i][s].m3 & isl3) && na1;
      assign rf_ra[2*i+s] = s == 0 ? win[i].rs1 : win[i].rs2;
      assign rf_en[2*i+s] = !(sr[i][s].a1 || sr[i][s].o4 || sr[i][s].a4);
      assign pr = pick(sr[i][s].m2, r2);
      assign pe = pick(sr[i][s].m3, e3x);
      assign pw = pick(sr[i][s].m4, wb_d);
      assign nr = {32{na1}} & (pr | pe | (pw & {32{!sr[i][s].o4}}));
      if (s == 0) begin : g_nrf assign nrf[i] = nr; end
      if (s == 0 && i == LDP) begin : g_a
        (* keep = "true" *) logic [31:0] ea;     // 固定下来：不然综合会把它拆开并到后面一级，load 的低 8 位就多一级
        assign ea = nr | rf_rd[2*i];
        ld_or #(.N(0)) u_ld (.ld(lds[i][0]), .early(ea), .g0(l3s[i][0]), .x0(ldr3), .x1(32'd0), .l(ldb), .rest);
      end else if (s == 0) begin : g_a
        assign rest = nr | rf_rd[2*i] | ({32{l3s[i][0]}} & ldr3);
      end else begin : g_b                     // 用立即数的指令 rs2 = 0，其他各路都是 0
        assign rest = nr | rf_rd[2*i+1] | ({32{win[i].b_imm}} & win_p[i].imm) | ({32{l3s[i][1]}} & ldr3);
        assign shn[i] = rest[4:0];
      end
      assign val[i][s] = last_or(es, r1, rest);
    end
  end
  // 访存基址单独算一份、单独放寄存器：不用在 E1 再从三个口里选。用第一条访存所在的口的；没有访存时是什么都行，所以不用看最后一个口。
  // 最后一级是"load 的数据"和"其余的（含 ALU 当拍的加法结果）"二选一（F7），两边都只过一个 LUT
  logic [31:0]       base, bnf;                // bnf：RAM 来的 load 数据的使能（在后面 load 数据对齐的地方算）
  logic [RAM_AW-1:0] basem;                    // 同 base，给 RAM 地址用的那一份
  logic [W-1:0][RAM_AW-1:0] s1m;
  logic [31:0]       dm_w;                     // RAM 来的 load 数据（按字）
  (* keep = "true" *) logic [31:0] bnr, brfd;
  logic [31:0] brfx;
  (* keep = "true" *) logic [1:0]  bes;
  logic        bld, bl3;
  always_comb begin
    bnr = nrf[W-1]; bes = sr[W-1][0].es; bld = lds[W-1][0]; bl3 = l3s[W-1][0];
    for (int i = W-2; i >= 0; i--) if (win[i].mem) begin
      bnr = nrf[i]; bes = sr[i][0].es; bld = lds[i][0]; bl3 = l3s[i][0];
    end
    brfx = '0;
    for (int i = 0; i < W; i++) begin
      rfb_en[i] = rf_en[2*i] && (i == W-1 || win[i].mem);
      for (int j = 0; j < i; j++) if (win[j].mem) rfb_en[i] = 1'b0;
      brfx = brfx | rfb[i];
    end
  end
  assign brfd = brfx | bnr | ({32{bl3}} & ldr3);
  for (genvar i = 0; i < W; i++) begin : g_s1m assign s1m[i] = s1o[i][RAM_AW-1:0]; end
  base_sel              u_ba (.es(bes), .r(s1o), .rest(brfd), .ld(bld), .m(dm_w), .nf(bnf), .f(ldb.f), .y(base));
  base_sel #(.N(RAM_AW)) u_bm (.es(bes), .r(s1m), .rest(brfd[RAM_AW-1:0]), .ld(bld), .m(dm_w[RAM_AW-1:0]), .nf(bnf[RAM_AW-1:0]), .f(ldb.f[RAM_AW-1:0]), .y(basem));
  // 乘法的第二个操作数是 E2 的 load 时：数据这一拍末尾也进 ldr3，乘法在 E1 从那里取就行（mls：要这么取）
  logic [W-1:0] iux;                           // 第一条乘法在哪个口
  logic         mld, mls;
  for (genvar i = 0; i < W; i++) begin : g_iu
    if (i == 0) begin : g_f assign iux[i] = win[i].is_mul; end
    else        begin : g_o assign iux[i] = win[i].is_mul && !(|iux[i-1:0]); end
  end
  always_comb begin mld = 1'b0; for (int i = 0; i < W; i++) mld = mld | (iux[i] & lds[i][1]); end
  always_comb begin
    logic um, uu, ub;
    um = 1'b0; uu = 1'b0; ub = 1'b0; is_x = '0;
    for (int i = 0; i < W; i++) begin
      is_x[i].u    = uop_join(win[i], win_p[i]);
      if (i == 0 && wirq) begin is_x[i].u.exc = 1'b1; is_x[i].u.cause = wcause; end
      is_x[i].late = (win[i].is_alu || win[i].is_br) && (|nes[i]);
      is_x[i].lng  = i == 0 && lgx && !win_p[i].exc;      // 带异常的（比如非法指令，译码时归在哪一类是随便的）不登记
      is_x[i].n2   = (i == 0 && lgx) || win[i].is_mul || is_x[i].late;
      is_x[i].s1   = late_s[i][0];
      is_x[i].s2   = late_s[i][1];
      is_x[i].p1   = wb_s[i][0];
      is_x[i].p2   = wb_s[i][1];
      is_x[i].dup  = wdup[i];
      is_x[i].gs   = win_p[i].alu.rsel == R_SUM && !win[i].mem;
      is_x[i].gh   = win_p[i].alu.rsel == R_SHIFT;
      is_x[i].gt   = win_p[i].alu.rsel == R_MISC && win_p[i].alu.misc == 2'd0;
      is_x[i].bm   = (win[i].is_br && !is_x[i].late) ? {1'b1, win_p[i].insn[14], win_p[i].insn[12] ^ win_p[i].pred} : 3'b000;
      is_x[i].im   = win[i].mem && !um;
      is_x[i].iu   = win[i].is_mul && !uu;
      is_x[i].ib   = (win[i].is_br || win[i].is_jalr) && !ub;
      is_x[i].a    = val[i][0];
      is_x[i].b    = val[i][1];
      um = um | win[i].mem; uu = uu | win[i].is_mul; ub = ub | win[i].brj;
    end
  end

  // ============================================================ E1：早期 ALU、分支、访存地址
  for (genvar i = 0; i < W; i++) begin : g_alu1
    alu #(.SHADD(i == 0)) u_alu (
               .en(1'b1), .is_sum(e1[i].gs), .is_sh(e1[i].gh), .is_slt(e1[i].gt), .sa(sa1[i]), .right(rt1[i]), .rr(rr1[i]), .op(e1[i].u.alu), .a(e1[i].a), .b(e1[i].b), .link(e1[i].u.alt), .pass(32'd0),
               .y(r1[i]), .s(s1o[i]), .eq(eq1[i]), .lt(lt1[i]));
    assign t1[i]  = redir_on(va1[i], e1[i].bm, lt1[i], eq1[i]);
  end
  logic [W-1:0]  kill1;
  logic [31:0]   br1_pc;
  logic          br1_tk;
  logic          ld1, st1, st2;                // E1 / E2 里有 load / store（同组最多一条访存）。ld1 要选 RAM 的地址，和 v_e1 一样在 IS 末尾就算好
  logic [31:0]   ad1, ad2, ad3, ma1, mi1;      // ma1、mi1：这一组访存指令的基址和偏移，IS 就选好
  // RAM 的地址单独用一份基址、偏移和加法器。没有发射 load 时偏移（mio）清零，这样写缓冲、协处理器的地址可以在加法器的输入上顶替基址，
  // 加法器出来直接到 RAM，不用再选一次（从这里到 64 个块 RAM 是全核最长的几根线）
  (* keep = "true" *) logic [RAM_AW-1:0] mar, mio;
  logic [RAM_AW-1:0] ma_o, ma_s;               // 不是 load 时的地址；最后的地址（字节）
  logic [31:0]   jt1, ja1, ji1;                // jalr 的目标地址；ji1：它的偏移
  logic [31:0]   mul_i, mul_a, mul_b;
  always_comb begin
    rd1_pc = '0; fq_ra1 = '0; br1_pc = '0; br1_tk = 1'b0; ja1 = '0; mul_a = '0; mul_b = '0;
    for (int i = 0; i < W; i++) begin
      kill1[i] = |(t1 & ((W'(1) << i) - 1'b1));             // 前面的分支猜错，后面的取消
      rd1_pc = rd1_pc | ({32{e1[i].ib}} & e1[i].u.alt);
      br1_pc = br1_pc | ({32{e1[i].ib}} & e1[i].u.pc);
      fq_ra1 = fq_ra1 | ({PKTW{e1[i].ib}} & e1[i].u.pkt);
      br1_tk = br1_tk | (e1[i].ib & !e1[i].u.pred);
      ja1    = ja1 | ({32{e1[i].ib}} & e1[i].a);
      mul_a  = mul_a | ({32{e1[i].iu}} & e1[i].a);
      mul_b  = mul_b | ({32{e1[i].iu}} & e1[i].b);
    end
    mul_b = mul_b | ({32{mls}} & ldr3);        // 来自 load 时 e1.b 是 0
    rd1_hist = br1_tk ? hist_push(fq1.hist, br1_pc, rd1_pc) : fq1.hist;
  end
  assign ad1 = ma1 + mi1;
  assign jt1 = ja1 + ji1;
  mul_unit u_mul (.clk, .insn(mul_i), .a(mul_a), .b(mul_b), .y(mul_y));

  // 写缓冲前递：在 E1 就比较好"基址 + 偏移 是否等于某个 store 的地址"（不用等加法器进位），E2 只剩选数据
  sb_t [SB_N-1:0]  sb;
  logic [SBW-1:0]  sb_h, sb_t_;
  logic [SBW:0]    sb_n, sb_nn;                // 有几项；下一拍有几项
  logic            sb_push, sb_pop, st3_v, io2;
  logic            sb_undo;                    // 上一拍入队的 store 其实在错误路径上，撤销
  sb_t             st3;                        // E3 里的 store
  logic [3:0]      stm2;                       // E2 里的 store 写哪些字节
  // 每个字节从哪里前递。E1 比到"每一级里是谁"，级与级之间谁更年轻留到 E2：
  // fa = 写缓冲里已有的（独热，只留最年轻的）；fn = E3 的 store（下一拍它是写缓冲里最新的一项）；fe = E2 的 store（下一拍它在 E3）
  logic [3:0][SB_N-1:0] fa1, fa2;
  logic [3:0]      fn1, fn2, fe1, fe2, fv2;    // fv2：三种里有没有
  logic [SBW-1:0]  sbt2;                       // 上一拍的 sb_t_
  function automatic logic [RAM_AW-1:2] same_bits(input logic [RAM_AW-1:0] a, input logic [RAM_AW-1:0] b, input logic [RAM_AW-1:2] k);   // 全 1 = a + b 就是第 k 个字
    logic [RAM_AW:2] c;
    logic [2:0] lo;
    lo = {1'b0, a[1:0]} + {1'b0, b[1:0]};
    c[2] = lo[2];
    for (int i = 2; i < RAM_AW; i++) begin
      c[i+1] = (a[i] & b[i]) | ((a[i] | b[i]) & ~k[i]);
      same_bits[i] = (a[i] ^ b[i] ^ k[i]) == c[i];
    end
  endfunction
  function automatic logic [3:0] st_mask(input logic [2:0] f3, input logic [1:0] o);
    st_mask = f3[1] ? 4'b1111 : f3[0] ? 4'b0011 << o : 4'b0001 << o;
  endfunction
  assign io2  = ad2[31:RAM_AW] != RAM_BASE[31:RAM_AW];
  assign stm2 = st_mask(f32, ad2[1:0]);
  logic [SB_N-1:0] sb_v;                       // 每一项有效并且是写 RAM 的
  function automatic logic younger(input int l, input int k, input logic [SBW-1:0] h);   // 队头是 h 时，l 项比 k 项年轻
    younger = SBW'(SBW'(l) - h) > SBW'(SBW'(k) - h);
  endfunction
  // 逐位比较的结果每 6 位一组相与（keep 固定分组，正好一级），有效位并进最后一组
  (* keep = "true" *) logic [SB_N+1:0][2:0] sg;
  (* keep = "true" *) logic [3:0][SB_N-1:0] sc;           // 写缓冲第 k 项命中，并且写了这个字节
  always_comb begin
    logic [RAM_AW-1:2] x;
    x = '0;
    for (int k = 0; k < SB_N + 2; k++) begin
      x = same_bits(ma1[RAM_AW-1:0], mi1[RAM_AW-1:0], k < SB_N ? sb[k < SB_N ? k : 0].a[RAM_AW-1:2] : k == SB_N ? ad3[RAM_AW-1:2] : ad2[RAM_AW-1:2]);
      sg[k] = {&x[RAM_AW-1:14] && (k < SB_N ? sb_v[k < SB_N ? k : 0] : k == SB_N ? st3_v && !st3.io : st2 && !io2), &x[13:8], &x[7:2]};
    end
    for (int y = 0; y < 4; y++) begin
      for (int k = 0; k < SB_N; k++) sc[y][k] = &sg[k] && sb[k].m[y];
      for (int k = 0; k < SB_N; k++) begin     // 有更年轻的也命中，就不选这一项
        fa1[y][k] = sc[y][k];
        for (int l = 0; l < SB_N; l++) if (l != k && sc[y][l] && younger(l, k, sb_h)) fa1[y][k] = 1'b0;
      end
      fn1[y] = &sg[SB_N] && st3.m[y];
      fe1[y] = &sg[SB_N+1] && stm2[y];
    end
  end

  // ============================================================ E2：取数、对齐检查、CSR 读、jalr 检查
  function automatic logic [31:0] ld_ext(input logic [31:0] w, input logic [1:0] o, input logic [2:0] f3);
    logic [31:0] t;
    t = w >> {o, 3'b000};
    case (f3[1:0])
      2'd0:    ld_ext = {{24{t[7] & ~f3[2]}}, t[7:0]};
      2'd1:    ld_ext = {{16{t[15] & ~f3[2]}}, t[15:0]};
      default: ld_ext = t;
    endcase
  endfunction
  // load 的数据对齐。半字和字的第 1 字节总是取自 {地址[1], 1}；没对齐的会变成异常，结果没人用
  // 前递来的数据有两处：E3 的 store（c3，刚从寄存器出来还要选口）、写缓冲。各自先对齐，再二选一
  (* keep = "true" *) logic [3:0][SBW-1:0] fsel;      // RAM 里的第 y 字节从写缓冲的哪一项来
  logic [3:0][7:0] sbd;                        // 那一项的这个字节
  logic [31:0]     c3;                         // E3 的 store 要写的数据，没有按地址排
  logic [4:0][1:0] fp;                         // load 的第 0..3 字节、符号位所在字节，在 RAM 里是第几个
  logic [4:0][1:0] fc;                         // 同一个字节在 c3 里是第几个（半字、字节的 store 总是用 c3 的低位）
  logic [4:0]      fe, fv;                     // 它从 E3 的 store 来；有前递
  always_comb begin
    for (int y = 0; y < 4; y++) begin
      fv2[y]  = |fa2[y] || fn2[y] || fe2[y];
      fsel[y] = fn2[y] ? sbt2 : '0;
      for (int k = 0; k < SB_N; k++) if (!fn2[y] && fa2[y][k]) fsel[y] = fsel[y] | SBW'(k);
    end
    fp  = {ad2[1], ad2[0] | f32[0], 2'd3, 2'd2, ad2[1], 1'b1, ad2[1:0]};
    for (int n = 0; n < 5; n++) begin
      fc[n] = f33[1] ? fp[n] : f33[0] ? {1'b0, fp[n][0]} : 2'd0;
      fe[n] = fe2[fp[n]];
      fv[n] = fv2[fp[n]];
    end
  end
  (* keep = "true" *) logic [31:0] ldf;        // 前递来的数据（固定下来，不然综合会把个别位和后面的合并，反而多一级）
  for (genvar y = 0; y < 4; y++) begin : g_sbd
    assign sbd[y] = sb[fsel[y]].d[8*y +: 8];
    assign ldf[8*y +: 8] = fe[y] ? c3[8*fc[y] +: 8] : {8{fv[y]}} & sbd[fp[y]];
  end
  assign ldb.f   = ldf;
  assign ldb.fse = fe[4]; assign ldb.fsc = c3[{fc[4], 3'd7}];
  assign ldb.fsv = fv[4]; assign ldb.fss = sbd[fp[4]][7];
  assign ldb.w   = f32[1];
  assign ldb.nb  = f32[1] || f32[0];
  assign ldb.sx  = !f32[2] && !f32[1];
  assign ldb.sb  = !f32[2] && !f32[1] && !f32[0];
  // RAM 出来已经过了 2.5 ns，选哪个 bank、选哪个字节一级做完（ram_sel）。放两份：ldb 给 IS 的操作数，ldc 给 E3。
  // 不是 load 的那一拍从第 0 个字节开始，读出来的就是整个字（给协处理器）
  logic [31:0]     dm_rdata;
  logic [3:0]      sn2;                        // 符号位在哪个 bank、第几个字节
  always_ff @(posedge clk) sn2 <= {ma_s[3:1], ma_s[0] | f31[0]};
  bank_sel u_rsw (.clk, .q(dm_q), .kn(ma_s[3:2]), .d(dm_w));       // 给访存基址的，只有 lw 会用到：不对齐、不扩展
  assign bnf  = {{8{!fv[3]}}, {8{!fv[2]}}, {8{!fv[1]}}, {8{!fv[0]}}};
  ram_sel u_rsb (.clk, .q(dm_q), .kn(ma_s[3:2]), .bn(ma_s[1:0]), .d(ldb.d));
  ram_sel u_rsc (.clk, .q(dm_q), .kn(ma_s[3:2]), .bn(ma_s[1:0]), .d(dm_rdata));
  always_comb begin ldc = ldb; ldc.d = dm_rdata; end
  for (genvar b = 0; b < 4; b++) begin : g_s16 for (genvar y = 0; y < 4; y++) begin : g_y assign ldb.s16[4*b + y] = dm_q[b][8*y + 7]; end end
  assign ldb.sn  = sn2;
  assign ldb.ed  = {ldb.w && !fv[3], ldb.w && !fv[2], ldb.nb && !fv[1], !fv[0]};
  assign ldb.eh  = ldb.sx && !fv[4];
  assign ldb.eb  = ldb.sb && !fv[4];
  logic [31:0] csr_rd, csr_wd2, csr_src;
  logic        bad2;                           // 访存地址没对齐
  assign bad2 = (f32[1:0] == 2'd1 && ad2[0]) || (f32[1:0] == 2'd2 && ad2[1:0] != 0);
  assign csr_src = e2[0].u.f3[2] ? {27'd0, e2[0].u.insn[19:15]} : e2[0].r;
  always_comb begin
    case (e2[0].u.f3[1:0])
      2'd1:    csr_wd2 = csr_src;
      2'd2:    csr_wd2 = csr_rd | csr_src;
      default: csr_wd2 = csr_rd & ~csr_src;
    endcase
  end
  logic [W-1:0][1:0][31:0] val2;               // 晚取以后的操作数
  logic [W-1:0][4:0]       sh2n;               // 晚期移位的移位量
  for (genvar i = 0; i < W; i++) begin : g_e2
    assign r2[i]   = e2[i].r;
    assign ild2[i] = e2[i].u.is_load;
    for (genvar s = 0; s < 2; s++) begin : g_s
      logic [W-1:0] m2, m3, m4;
      logic         ld;
      (* keep = "true" *) logic [1:0]  es;
      (* keep = "true" *) logic [31:0] early, rest, pr, pw;
      assign {m4, m3, m2} = s == 0 ? e2[i].s1 : e2[i].s2;
      assign ld = |(m2 & ild2);
      assign pr = pick(m2 & ~ild2, r2);
      assign pw = pick(m4, wb_d);
      assign early = pr | pw | ({32{~(|{m4, m3, m2})}} & (s == 0 ? e2[i].a : e2[i].b)) | ({32{|(m3 & mul3)}} & mul_y);
      if (i == LDP && s == 0) begin : g_ld
        ld_or #(.N(3)) u_ld (.ld, .early, .g0(1'b0), .x0(32'd0), .x1(32'd0), .l(ldc), .rest);
      end else begin : g_nold assign rest = early; end
      assign es = enc(m3);
      assign val2[i][s] = last_or(es, r3, rest);
      // 移位量只会来自同组前面的、WB、或者发射时就有的（来自 E3 的在 IS 等过一拍，见 bm）
      if (s == 1) begin : g_sh assign sh2n[i] = pr[4:0] | pw[4:0] | ({5{~(|{m4, m3, m2})}} & e2[i].b[4:0]); end
    end
  end
  ex_t [W-1:0] n3;                             // 进 E3 的内容
  (* keep = "true" *) logic [31:0] tvec, tvec0;       // 异常入口；0 口的可能是中断，按原因加偏移
  assign tvec  = {mtvec[31:2], 2'b00};
  assign tvec0 = {mtvec[31:2], 2'b00} + ((mtvec[0] && e2[0].u.cause[5]) ? {25'd0, e2[0].u.cause[4:0], 2'b00} : 32'd0);
  // load 的数据进 E3 只存一份（ldr3），再按口并进各自的结果
  logic [W-1:0]       n3ld;                    // 结果是 load 的数据
  logic [31:0]        ldn;
  ld_or u_ldr (.ld(1'b1), .early(32'd0), .g0(1'b0), .x0(32'd0), .x1(32'd0), .l(ldc), .rest(ldn));
  always_ff @(posedge clk) begin ldr3 <= ldn; isl3 <= n3ld; end
  always_comb for (int i = 0; i < W; i++) begin
    logic sysop, ex, ld;
    logic [31:0] r;                            // 结果里早到的部分
    n3[i] = e2[i];
    sysop = i == 0 && e2[i].u.is_sys && e2[i].u.insn[6:0] == 7'b1110011;      // CSR 指令只会在 0 口
    ex    = e2[i].u.exc;
    ld    = e2[i].u.is_load;
    r     = sysop ? csr_rd : (e2[i].late || e2[i].u.is_mul || ld) ? 32'd0 : e2[i].r;
    if (ex) begin
      ld = 1'b0;
      r  = e2[i].u.cause == 6'd2 ? e2[i].u.insn : (e2[i].u.cause == 6'd1 || e2[i].u.cause == 6'd3) ? e2[i].u.pc
         : e2[i].u.cause == 6'd0 ? e2[i].u.imm : 32'd0;
    end
    else if (is_mem(e2[i].u) && bad2)             begin ex = 1'b1; n3[i].u.cause = e2[i].u.is_load ? 6'd4 : 6'd6; r = e2[i].r; ld = 1'b0; end
    else if (e2[i].u.is_jalr && e2[i].u.alt[1])   begin ex = 1'b1; n3[i].u.cause = 6'd0; r = e2[i].u.alt; end
    else if (e2[i].u.is_br && e2[i].u.is_sys && e2[i].taken) begin ex = 1'b1; n3[i].u.cause = 6'd0; r = e2[i].u.imm; end   // 分支目标没对齐（单独发射）
    n3ld[i] = ld;
    n3[i].r    = r;
    n3[i].kill = ex;
    n3[i].u.exc = ex;
    n3[i].jmis = e2[i].u.is_jalr && e2[i].u.alt != fq2.npc;
    n3[i].mm   = e2[i].u.is_load && io2;
    // 一定要改道的：异常、jalr 猜错、外设读、mret、fence.i；晚期分支要等 E3 比较完
    if (ex || n3[i].jmis || n3[i].mm || (sysop && e2[i].u.insn == 32'h3020_0073) || (e2[i].u.insn[6:0] == 7'b0001111 && e2[i].u.f3[0]))
      n3[i].bm = 3'b001;
    else
      n3[i].bm = (e2[i].u.is_br && e2[i].late) ? {1'b1, e2[i].u.f3[2], e2[i].u.f3[0] ^ e2[i].u.pred} : 3'b000;
    n3[i].gs = e2[i].gs && e2[i].late;
    n3[i].gh = e2[i].gh && e2[i].late;
    n3[i].gt = 1'b0;
    if (ex)         n3[i].rt = i == 0 ? tvec0 : tvec;
    else if (sysop) n3[i].rt = mepc;
    else            n3[i].rt = e2[i].u.alt;           // 分支的另一条路、jalr 算出的目标，其他指令是 pc + 4
    n3[i].a = val2[i][0];
    n3[i].b = val2[i][1];
  end

  // ============================================================ E3：晚期 ALU、乘法结果、改道、提交
  logic [W-1:0]       tkx, go3;                // go3 = 这条指令提交
  logic [W-1:0][31:0] rtx;
  logic               mm_ok;
  // 上一拍 E3 里的几件事在哪个口做的，当时都没管同组前面有没有改道；这一拍确认（after3：前面确实改道了，撤销）
  logic [W-1:0]       stq3, mmq3, kq3;         // store 进写缓冲、外设读、带异常的（最前面一条）
  function automatic logic after3(input logic [W-1:0] p, input logic [W-1:0] x);
    after3 = 1'b0;
    for (int i = 0; i < W; i++) if (p[i] && |(x & ((W'(1) << i) - 1'b1))) after3 = 1'b1;
  endfunction
  for (genvar i = 0; i < W; i++) begin : g_alu3
    alu #(.LATE(1'b1), .SHIFT(!(W == 3 && i == W-1))) u_alu (
               .en(e3[i].late), .is_sum(e3[i].gs), .is_sh(e3[i].gh), .is_slt(1'b0), .sa(sa3[i]), .right(rt3[i]), .rr(rr3[i]), .op(e3[i].u.alu), .a(e3[i].a), .b(e3[i].b), .link(32'd0), .pass(e3r[i]),
               .y(r3[i]), .s(s3o_nc[i]), .eq(eq3[i]), .lt(lt3[i]));
    assign e3x[i]  = e3[i].r;
    assign e3r[i]  = e3[i].r | ({32{isl3[i]}} & ldr3);
    assign mul3[i] = e3[i].u.is_mul;
    assign r3m[i]  = r3[i] | ({32{mul3[i]}} & mul_y);
    assign tkx[i]  = e3[i].late ? (e3[i].u.f3[2] ? lt3[i] : eq3[i]) ^ e3[i].u.f3[0] : e3[i].taken;
    assign t3[i]   = redir_on(va3[i], e3[i].bm, lt3[i], eq3[i]);
    assign rtx[i]  = (e3[i].mm && !mm_ok && !e3[i].kill) ? e3[i].u.pc : e3[i].rt;       // 外设读：能接就转成长指令，不能接就重来
  end
  logic [W-1:0] ob3, om3;                      // 独热：分支和 jalr、访存在哪个口
  assign long3 = va3[0] && e3[0].lng;          // 长指令只在 0 口，前面没有能取消它的
  always_comb begin
    logic older;
    older = 1'b0;
    for (int i = 0; i < W; i++) begin
      ob3[i] = va3[i] && e3[i].ib;
      om3[i] = va3[i] && is_mem(e3[i].u);
      go3[i] = va3[i] && !older && !e3[i].kill && !(e3[i].mm && !mm_ok);
      older = older | t3[i];
    end
  end

  // 改道时恢复预测器的历史和返回地址栈（E1 改道的那份在 E1 算）
  uop_t        b3;
  logic        b3_v, b3_link, b3_ret, b3_tk, b3_je;     // b3_je：有 jalr 猜错了目标
  logic [W-1:0] jq, bq;                        // 上一拍：b3_je 在哪个口；条件分支在哪个口
  logic        jm_ok, upd_mq;                  // 上一拍猜错的 jalr 提交了；上一拍的条件分支猜错了（提交了没有看 upd_ok）
  logic [31:0] b3_rt;
  always_comb begin
    b3 = '0; b3_v = |ob3; b3_tk = 1'b0; b3_rt = '0; b3_je = 1'b0;
    for (int i = 0; i < W; i++) begin
      if (e3[i].ib) begin b3 = b3 | e3[i].u; b3_rt = b3_rt | e3[i].rt; end
      if (ob3[i])   begin b3_tk = b3_tk | tkx[i] | e3[i].u.is_jalr; b3_je = b3_je | e3[i].jmis; end
    end
    b3_link = b3.insn[11:7] == 5'd1 || b3.insn[11:7] == 5'd5;
    b3_ret  = !b3_link && (b3.insn[19:15] == 5'd1 || b3.insn[19:15] == 5'd5);
    rd3_fix  = b3_v;
    rd3_hist = (!b3.pred || b3.is_jalr) ? hist_push(fq3.hist, b3.pc, b3_rt) : fq3.hist;
    rd3_ras  = !b3.is_jalr ? fq3.ras : b3_link ? fq3.ras + 1'b1 : b3_ret ? fq3.ras - 1'b1 : fq3.ras;
  end
  assign nlp_sel   = b3_je && !b3_ret;
  assign nlp_ok    = jm_ok;
  assign jm_ok  = |jq && !after3(jq, x3q);
  assign upd_ok = |bq && !after3(bq, x3q);
  always_ff @(posedge clk) begin
    for (int i = 0; i < W; i++) begin
      jq[i] <= ob3[i] && e3[i].jmis && !e3[i].kill && !rst;
      bq[i] <= ob3[i] && e3[i].u.is_br && !e3[i].kill && !rst;
    end
    upd_mq <= upd.mis;
  end
  assign nlp_wkey  = fq3.key;
  assign nlp_wslot = 2'(b3.pc[3:2] - fq3.key[1:0]);
  assign nlp_wtgt  = b3_rt;

  // ============================================================ 流水线寄存器
  logic [W-1:0] wld, wst;
  logic         ld1n;                          // 下一拍 E1 里有 load。改道那一拍发射的也算（它会被取消，多读一次 RAM 没有害处），这样少一级
  logic [RAM_AW-1:0] mion;
  assign ld1n = |(issue & wld);
  always_comb begin mion = '0; for (int i = 0; i < W; i++) if (is_x[i].im) mion = mion | win_p[i].imm[RAM_AW-1:0]; end
  always_ff @(posedge clk) begin mar <= basem; if (!ld1n) mio <= '0; else mio <= mion; end
  always_comb for (int i = 0; i < W; i++) begin wld[i] = win[i].is_load; wst[i] = win[i].is_store; end
  always_ff @(posedge clk) begin
    if (rst) begin v_e1 <= '0; v_e2 <= '0; v_e3 <= '0; v_wb <= '0; ld1 <= 1'b0; st1 <= 1'b0; st2 <= 1'b0; rdq <= 1'b0; rdq3 <= 1'b0; x3q <= '0; end
    else begin
      rdq  <= |{t1, t3};
      rdq3 <= |t3;
      x3q  <= t3;
      v_e1 <= rdq ? '0 : issue;
      ld1  <= ld1n;
      st1  <= !rdq && |(issue & wst);
      v_e2 <= va1 & ~kill1;
      v_e3 <= rdq3 ? '0 : v_e2;
      v_wb <= go3;
      st2  <= st1;                             // 可能比 v_e2 多算（错误路径上的），那时后面的 load 也会被取消
    end
    p1q <= rd1_pc; p3q <= rtx;
    ma1 <= base; mls <= mld;
    e1  <= is_x;
    e3  <= n3;
    fq2 <= fq1; fq3 <= fq2;
    ad2 <= ad1; ad3 <= ad2; f32 <= f31; f33 <= f32; fa2 <= fa1; fn2 <= fn1; fe2 <= fe1; sbt2 <= sb_t_;
    mi1 <= '0; f31 <= '0; mul_i <= '0; ji1 <= '0;      // 每组最多一条访存、一条乘法、一条 jalr，先选出来（下面的循环里只有一个会赋值）
    for (int i = 0; i < W; i++) begin
      if (is_x[i].im) begin mi1 <= win_p[i].imm; f31 <= win_p[i].insn[14:12]; end
      if (is_x[i].iu) mul_i <= win_p[i].insn;
      if (is_x[i].ib) ji1 <= win_p[i].imm;
      sa1[i] <= shn[i];          rt1[i] <= win_p[i].alu.right;  rr1[i] <= win_p[i].alu.right ? shn[i] : -shn[i];
      sa3[i] <= sh2n[i];         rt3[i] <= e2[i].u.alu.right;   rr3[i] <= e2[i].u.alu.right ? sh2n[i] : -sh2n[i];
      e2[i]       <= e1[i];
      e2[i].r     <= r1[i] | ({32{is_mem(e1[i].u)}} & ad1);
      if (|e1[i].p1) e2[i].a <= pick(e1[i].p1, wb_d);
      if (|e1[i].p2) e2[i].b <= pick(e1[i].p2, wb_d);
      e2[i].taken <= (e1[i].u.f3[2] ? lt1[i] : eq1[i]) ^ e1[i].u.f3[0];
      if (e1[i].u.is_jalr) e2[i].u.alt <= {jt1[31:1], 1'b0};
      wb_we[i] <= e3[i].u.rd_we && !e3[i].lng && !e3[i].mm;
      wb_rd[i] <= e3[i].u.rd;
      wb_d[i]  <= r3m[i];
    end
    if (lwb_wr) begin wb_rd[W-1] <= lwb_rd; wb_d[W-1] <= lwb_d; end       // 长指令的结果借用最后一个口（它这拍没有要写的）
    lwb_q <= lwb_wr && lwb_we && !rst;
  end

  // 训练分支预测器
  always_comb begin
    upd.v     = |ob3 && b3.is_br;              // 提不提交下一拍才知道（upd_ok）
    upd.taken = b3_tk;
    upd.mis   = b3_tk != b3.pred;
    upd.pc    = b3.pc;
    upd.hist  = fq3.hist;
    upd.meta  = b3.meta;
  end

  // ============================================================ 写缓冲和数据口
  logic        io3;
  always_comb begin
    c3 = '0; st3_v = 1'b0;
    for (int i = 0; i < W; i++) begin c3 = c3 | ({32{e3[i].im}} & e3[i].b); st3_v = st3_v | (v_e3[i] & e3[i].u.is_store); end
    st3.io = io3;
    st3.a  = ad3[31:2];
    st3.m  = st_mask(f33, ad3[1:0]);
    st3.d  = f33[1] ? c3 : f33[0] ? {2{c3[15:0]}} : {4{c3[7:0]}};
    sb_push = 1'b0;
    for (int i = 0; i < W; i++) sb_push = sb_push | (va3[i] & e3[i].u.is_store & ~e3[i].kill);
  end
  // 撤销的那一拍 E3 里都是错误路径（va3 = 0），不会有新的入队
  assign sb_undo = after3(stq3, x3q);
  always_ff @(posedge clk) for (int i = 0; i < W; i++) begin
    stq3[i] <= va3[i] && e3[i].u.is_store && !e3[i].kill && !rst;
    mmq3[i] <= va3[i] && e3[i].mm && !e3[i].kill && mm_ok && !rst;
  end
  always_ff @(posedge clk) io3 <= io2;
  // 队头单独放一份寄存器（和取指缓冲出口同样的做法），写 RAM 时不用再过 4 选 1
  sb_t            sbh, sbhn;                   // 队头；下一拍的队头
  logic [SBW-1:0] sb_h1;                       // sb_h + 1
  logic           sbh_go, sbh_gn, sb_new;      // 队头有、是写 RAM 的、并且肯定不会撤销；它下一拍的值；下一拍的队头是这一拍才入队的
  assign sb_h1  = sb_h + 1'b1;
  assign sbhn   = !(sb_pop || (st3_v && sb_t_ == sb_h)) ? sbh : (st3_v && (sb_t_ == sb_h || sb_t_ == sb_h1)) ? st3 : sb[sb_h1];
  assign sb_nn  = sb_n + (SBW+1)'(sb_push) - (SBW+1)'(sb_pop) - (SBW+1)'(sb_undo);
  // 刚入队的下一拍还可能撤销，所以它要是队头就晚一拍再写（只在写缓冲本来是空的时候才会晚）。这样写 RAM 的控制都从寄存器直接出来
  assign sb_new = st3_v && sb_t_ == (sb_pop ? sb_h1 : sb_h);
  assign sbh_gn = !rst && sb_nn != 0 && !sbhn.io && !sb_new;
  always_ff @(posedge clk) begin sbh <= sbhn; sbh_go <= sbh_gn; end
  // 协处理器的访存请求和响应各过一级寄存器片：它离核远，不让它的路径和核里的连成一条
  logic sb_ram, nm_go, bus_done_st;
  typedef struct packed { logic rd; logic [RAM_AW-1:2] a; logic [31:0] d; logic [3:0] m; } nm_t;
  logic                nm_v, nm_vn, nm_r, nr_v, nr_r;       // 过了寄存器片的请求（nm_vn：下一拍的）；RAM 读出来的响应
  nm_t                 nm, nm_n;
  rslice #(.N($bits(nm_t))) u_nmq (.clk, .rst, .iv(nice_mem_req_valid), .ir(nice_mem_req_ready),
    .id({nice_mem_req_read, nice_mem_req_addr[RAM_AW-1:2], nice_mem_req_wdata, nice_mem_req_wmask}), .ov(nm_v), .ore(nm_r), .od(nm), .ov_n(nm_vn), .od_n(nm_n));
  rslice #(.N(32)) u_nmr (.clk, .rst, .iv(nr_v), .ir(nr_r), .id(dm_rdata), .ov(nice_mem_rsp_valid), .ore(nice_mem_rsp_ready), .od(nice_mem_rsp_rdata), .ov_n(), .od_n());
  assign sb_ram = sbh_go && !ld1;
  assign sb_pop = sb_ram || bus_done_st;
  // RAM 每拍都读，读出来的数据只留一拍，所以要保证响应那边下一拍一定收得下才读
  assign nm_r   = !ld1 && !sbh_go && nr_r && !(nr_v && nice_mem_rsp_valid && !nice_mem_rsp_ready);
  assign nm_go  = nm_v && nm_r;
  // 不是 load 时谁用 RAM（写缓冲的队头优先，然后是协处理器）提前一拍选好：地址、数据、写使能都从寄存器直接出来，到 RAM 的路和 load 的地址一样长。
  // 队头要是这一拍才入队的，下一拍还不能写（sb_new），所以这里不用接 st3。
  // 协处理器的写不看 nm_r：没被接收的话，下一拍还是同样的地址和数据，再写一遍也没关系
  sb_t                 mo_s;
  logic [RAM_AW-1:2]   mo_an, mo_a;
  logic [3:0]          mo_m;
  logic                mo_w;
  logic [3:0][3:0]     mo_we;
  logic [31:0]         mo_d;
  assign mo_s  = sb_pop ? sb[sb_h1] : sbh;
  assign mo_an = sbh_gn ? mo_s.a[RAM_AW-1:2] : nm_n.a;
  assign mo_m  = sbh_gn ? mo_s.m : nm_n.m;
  assign mo_w  = sbh_gn || (nm_vn && !nm_n.rd);
  always_ff @(posedge clk) begin
    mo_a <= mo_an; mo_d <= sbh_gn ? mo_s.d : nm_n.d;
    for (int b = 0; b < 4; b++) mo_we[b] <= mo_m & {4{mo_w && mo_an[3:2] == 2'(b)}};
  end
  assign ma_o     = {mo_a, 2'b00};
  assign ma_s     = mio + (ld1 ? mar : ma_o);
  assign dm_addr  = ma_s[RAM_AW-1:2];
  assign dm_wdata = mo_d;
  for (genvar b = 0; b < 4; b++) begin : g_dwe assign dm_we[b] = mo_we[b] & {4{!ld1}}; end
  always_ff @(posedge clk) begin
    if (rst) begin sb_h <= '0; sb_t_ <= '0; sb_n <= '0; sb_v <= '0; nr_v <= 1'b0; end
    else begin
      if (sb_pop)  begin sb_h <= sb_h + 1'b1; sb_v[sb_h] <= 1'b0; end
      if (sb_push) begin sb_t_ <= sb_t_ + 1'b1; sb_v[sb_t_] <= !st3.io; end
      if (sb_undo) begin sb_t_ <= sb_t_ - 1'b1; sb_v[sb_t_ - 1'b1] <= 1'b0; end
      sb_n <= sb_nn;
      nr_v <= nm_go && nm.rd;                  // 只有读才有响应
    end
    if (st3_v) sb[sb_t_] <= st3;               // 没入队的也写，反正 sb_t_ 不动，下次覆盖
  end

  // ============================================================ 长指令：OITF、除法、外设、NICE
  logic [ITAGW-1:0] tag_new;
  logic             tag_free;
  logic [2:0]       stq, lgq;
  logic [ITAGW:0]   n_ot;
  logic             div_req, div_done, div_ack, mm_busy, mm_done, mm_ack, div_pend;
  logic [2:0]       div_f3;
  logic [31:0]      div_a, div_b, div_y, mm_data;
  logic [ITAGW-1:0] div_tag, mm_tag, lwb_tag;
  logic [31:0]      l3_a, l3_b;
  assign l3 = e3[0].u; assign l3_a = e3[0].a; assign l3_b = e3[0].b;
  logic             mq_v, mq_we;               // 刚提交的外设读（打一拍再登记，后面的指令这时都已经取消了）
  logic [4:0]       mq_rd;
  always_comb begin
    tag_new = '0; tag_free = 1'b0;
    for (int k = NTAG-1; k >= 0; k--) if (!ot_v[k]) begin tag_new = ITAGW'(k); tag_free = 1'b1; end
    mm_ok    = !mm_busy && sb_n == 0 && tag_free;
  end
  // 单独走的指令只从 0 口发射，前后都没有别的指令，不会被取消，所以跟着移位就行，"有没有"提前一拍算好
  always_ff @(posedge clk) begin
    logic si;
    si = issue[0] && win[0].is_sys && !rdq;
    sys_s   <= rst ? '0 : {sys_s[2:0], si};
    sys_fly <= !rst && (si || |sys_s[2:0]);
    sys_q   <= !rst && sys_s[3];
  end
  // 已占 n 项（0..4），路上还有 f 里那么多，再来一条放得下吗
  function automatic logic room4(input logic [2:0] n, input logic [2:0] f);
    logic f1, f2, f3;                          // 路上至少 1、2、3 条
    f1 = |f; f2 = (f[0] & f[1]) | (f[0] & f[2]) | (f[1] & f[2]); f3 = &f;
    case (n) 3'd0: room4 = 1'b1; 3'd1: room4 = !f3; 3'd2: room4 = !f2; 3'd3: room4 = !f1; default: room4 = 1'b0; endcase
  endfunction
  // 各级有没有 store / 长指令（被取消的也先算上，最多多等几拍）。再来一条放不放得下也提前一拍算好
  logic [ITAGW:0]   n_otn;                     // 下一拍的 n_ot
  assign n_otn = n_ot + (ITAGW+1)'(long3 || mq_v) - (ITAGW+1)'(lwb_wr);
  always_ff @(posedge clk) begin
    logic si, li;
    si = |(issue & wst) && !rdq; li = issue[0] && lgx && !rdq;
    if (rst) begin stq <= '0; lgq <= '0; sb_room <= 1'b1; tag_room <= 1'b1; end
    else begin
      stq <= {stq[1:0], si}; lgq <= {lgq[1:0], li};
      sb_room  <= room4(sb_nn, {stq[1:0], si});
      tag_room <= room4(n_otn, {lgq[1:0], li});
    end
  end
  assign lwb_wr = lwb_v && !(v_e3[W-1] && e3[W-1].u.rd_we && !e3[W-1].lng && !e3[W-1].mm);      // E3 最后一个口没有要写的
  always_ff @(posedge clk) begin
    if (rst) begin ot_v <= '0; div_pend <= 1'b0; div_req <= 1'b0; ot_nice <= '0; ot_we <= '0; n_ot <= '0; end
    else begin
      div_req <= long3 && l3.is_div;
      n_ot    <= n_otn;
      if (long3 || mq_v) begin
        ot_v[tag_new]    <= 1'b1;
        ot_nice[tag_new] <= long3 && l3.is_nice;
        ot_we[tag_new]   <= long3 ? l3.rd_we : mq_we;
        ot_rd[tag_new]   <= long3 ? l3.rd : mq_rd;
      end
      if (long3 && l3.is_div) div_pend <= 1'b1;
      else if (div_ack) div_pend <= 1'b0;
      if (lwb_wr) ot_v[lwb_tag] <= 1'b0;
    end
    for (int t = 0; t < NTAG; t++) ot_b[t] <= !rst && ((ot_v[t] && ot_we[t]) || (long3 && l3.rd_we && tag_new == ITAGW'(t)));
    if (long3) begin div_a <= l3_a; div_b <= l3_b; div_f3 <= l3.f3; end
    if (long3 && l3.is_div) div_tag <= tag_new;
  end
  logic div_busy_nc;
  div_unit u_div (.clk, .rst, .start(div_req), .f3(div_f3), .a(div_a), .b(div_b), .busy(div_busy_nc), .done(div_done), .ack(div_ack), .y(div_y));

  // 外设总线：同一时刻只有一个访问。读优先（它提交时写缓冲一定是空的，所以比后来的写更老）
  typedef enum logic [1:0] { B_IDLE, B_RD, B_WR } bst_e;
  bst_e bst;
  logic mm_req;
  logic [31:0] mm_addr;
  logic [2:0]  mm_f3;
  assign bus_done_st = bst == B_WR && bus_ack;
  always_ff @(posedge clk) begin
    if (rst) begin bst <= B_IDLE; bus_req <= 1'b0; mm_req <= 1'b0; mm_done <= 1'b0; end
    else begin
      if (mq_v) mm_req <= 1'b1;
      if (mm_ack) mm_done <= 1'b0;
      case (bst)
        B_IDLE:
          if (mm_req) begin bst <= B_RD; bus_req <= 1'b1; bus_we <= 1'b0; mm_req <= 1'b0; end
          else if (sb_n != 0 && sbh.io && !sb_undo) begin bst <= B_WR; bus_req <= 1'b1; bus_we <= 1'b1; end
        B_RD: if (bus_ack) begin bst <= B_IDLE; bus_req <= 1'b0; mm_done <= 1'b1; end
        default: if (bus_ack) begin bst <= B_IDLE; bus_req <= 1'b0; end
      endcase
    end
    if (!mm_busy) begin mm_addr <= ad3; mm_f3 <= f33; end        // mq_v 那一拍 mm_busy 已经是 1，之后保持
    for (int i = 0; i < W; i++) if (v_e3[i] && e3[i].mm) begin mq_rd <= e3[i].u.rd; mq_we <= e3[i].u.rd_we; end
    if (mq_v) mm_tag <= tag_new;
    if (bst == B_RD && bus_ack) mm_data <= ld_ext(bus_rdata, mm_addr[1:0], mm_f3);
    if (bst == B_IDLE) begin
      bus_addr  <= mm_req ? mm_addr : {sbh.a, 2'b00};
      bus_wdata <= sbh.d;
      bus_wstrb <= sbh.m;
    end
  end
  assign mm_busy = mq_v || mm_req || bst != B_IDLE || mm_done;

  // NICE 请求队列：提交以后才发给协处理器，发之前等写缓冲排空
  typedef struct packed { logic [31:0] i, a, b; logic [ITAGW-1:0] t; } nq_t;
  nq_t [NTAG-1:0]   nq;
  logic [ITAGW-1:0] nq_h, nq_t_;
  logic [ITAGW:0]   nq_n;
  logic             nq_push, nq_pop;
  assign nq_push = long3 && l3.is_nice;
  assign nice_req_valid = nq_n != 0 && sb_n == 0;
  assign nq_pop  = nice_req_valid && nice_req_ready;
  nq_t              nqi, nqo;                   // 刚提交的；队头，单独放一份寄存器
  logic [ITAGW-1:0] nq_h1;
  assign nqi   = '{i: l3.insn, a: l3_a, b: l3_b, t: tag_new};
  assign nq_h1 = nq_h + 1'b1;
  assign nice_req_inst = nqo.i; assign nice_req_rs1 = nqo.a; assign nice_req_rs2 = nqo.b; assign nice_req_itag = nqo.t;
  always_ff @(posedge clk) begin
    if (nq_pop || (long3 && nq_t_ == nq_h)) nqo <= (long3 && (nq_t_ == nq_h || nq_t_ == nq_h1)) ? nqi : nq[nq_h1];
    if (rst) begin nq_h <= '0; nq_t_ <= '0; nq_n <= '0; end
    else begin
      if (nq_push) nq_t_ <= nq_t_ + 1'b1;
      if (nq_pop)  nq_h  <= nq_h + 1'b1;
      nq_n <= nq_n + (ITAGW+1)'(nq_push) - (ITAGW+1)'(nq_pop);
    end
    if (long3) nq[nq_t_] <= nqi;
  end

  // 长指令写回：三个来源选一个，先锁存再写
  logic lwb_can;
  logic [ITAGW-1:0] lwb_tn;
  assign mq_v    = |mmq3 && !after3(mmq3, x3q);
  assign lwb_can = !lwb_v || lwb_wr;
  assign lwb_tn  = mm_done ? mm_tag : div_done ? div_tag : nice_rsp_itag;
  assign mm_ack  = lwb_can && mm_done;
  assign div_ack = lwb_can && div_done && !mm_done;
  assign nice_rsp_ready = lwb_can && !mm_done && !div_done;
  always_ff @(posedge clk) begin
    if (rst) lwb_v <= 1'b0;
    else if (lwb_can) lwb_v <= mm_done || div_done || nice_rsp_valid;
    if (lwb_can) begin
      lwb_d   <= mm_done ? mm_data : div_done ? div_y : nice_rsp_rdat;
      lwb_tag <= lwb_tn; lwb_rd <= ot_rd[lwb_tn]; lwb_we <= ot_we[lwb_tn];
    end
  end
  // IS 要等的几件事都提前一拍算好：有没有还没完成的 NICE、除法；前面的指令是不是全部做完了。
  // E1..E3 里被取消的指令也先算上：改道以后，正确路径的指令最早第 4 拍才到 IS，那时已经移走了
  logic [1:0] nice_s, div_s;                   // E1、E2 里有 NICE / 除法
  logic       empty_q, none_q;                 // 除了刚进 E1 的，后面各级、写缓冲、长指令都空了；上一拍一条都没发射（所以 E1 也空）
  assign drained = empty_q && none_q;
  always_ff @(posedge clk) begin
    logic ni, di, nt;
    nt = 1'b0;
    ni = issue[0] && win[0].is_nice && !rdq;
    di = issue[0] && win[0].is_div && !rdq;
    for (int t = 0; t < NTAG; t++) nt = nt | (ot_v[t] && ot_nice[t] && !(lwb_wr && lwb_tag == ITAGW'(t)));
    none_q   <= rst || !issue[0];
    nice_s   <= rst ? '0 : {nice_s[0], ni};
    div_s    <= rst ? '0 : {div_s[0], di};
    nice_out <= !rst && (ni || |nice_s || (long3 && l3.is_nice) || nt || nm_v || nice_mem_req_valid);      // 它的访存请求也都要做完
    div_out  <= !rst && (di || |div_s || (long3 && l3.is_div) || (div_pend && !div_ack));
    empty_q  <= !rst && !(|v_e1) && !(|v_e2) && !(|v_e3) && !mq_v && (sb_n == 0 || (sb_n == 1 && sb_pop))
             && (n_ot == 0 || (n_ot == 1 && lwb_wr)) && !(lwb_can ? (mm_done || div_done || nice_rsp_valid) : lwb_v);
  end
  always_comb begin
    for (int i = 0; i < W; i++) begin
      rf_we[i] = (v_wb[i] && wb_we[i]) || (i == W-1 && lwb_q); rf_wa[i] = wb_rd[i]; rf_wd[i] = wb_d[i];
    end
  end

  // ============================================================ CSR
  logic [CW-1:0] ncommit;
  logic [3:0]    ev;
  always_comb begin
    ncommit = '0;
    for (int i = 0; i < W; i++) ncommit = ncommit + CW'(v_wb[i]);
  end
  always_ff @(posedge clk) begin
    ev[0] <= (upd_ok && upd_mq) || jm_ok;               // 分支、间接跳转猜错
    ev[1] <= win_v[0] && !rdq && !issue[0];             // 有指令但是发不出去
    ev[2] <= !win_v[0] || rdq;                          // 前端没有指令（改道后的第一拍窗口还没清，也算）
    ev[3] <= upd_ok;                                    // 提交的条件分支
  end
  // CSR 的写、异常入口、mret 都打一拍，在 WB 生效。CSR 指令和 mret 单独走，不会被取消
  logic        trap, trap_q, csr_we, mret_q;
  logic [5:0]  trap_cause, cause_q;
  logic [31:0] trap_pc, trap_tval, epc_q, tval_q, csr_wd3, csr_wd4;
  logic [W-1:0] kill3;
  always_comb for (int i = 0; i < W; i++) kill3[i] = e3[i].kill;
  assign trap_q = |kq3 && !after3(kq3, x3q);
  // 数据取最前面那条带异常的；它前面有没有改道、这个异常算不算数，下一拍再确认（trap_q）
  always_comb begin
    logic older, k;
    older = 1'b0; k = 1'b0; trap = 1'b0; trap_cause = '0; trap_pc = '0; trap_tval = '0;
    for (int i = 0; i < W; i++) begin
      if (va3[i] && e3[i].kill && !older) trap = 1'b1;           // 只给仿真比对用
      if (va3[i] && e3[i].kill && !k) begin trap_cause = e3[i].u.cause; trap_pc = e3[i].u.pc; trap_tval = e3[i].r; end
      k = k | (va3[i] && e3[i].kill);
      older = older | t3[i];
    end
  end
  always_ff @(posedge clk) begin
    for (int i = 0; i < W; i++) kq3[i] <= va3[i] && e3[i].kill && !(|(v_e3 & kill3 & ((W'(1) << i) - 1'b1))) && !rst;
    cause_q <= trap_cause; epc_q <= trap_pc; tval_q <= trap_tval;
    mret_q  <= !rst && va3[0] && !e3[0].kill && e3[0].u.is_sys && e3[0].u.insn == 32'h3020_0073;
    csr_we  <= !rst && va3[0] && !e3[0].kill && e3[0].u.is_sys && e3[0].u.insn[6:0] == 7'b1110011 && e3[0].u.f3 != 3'd0 && (e3[0].u.f3[1:0] == 2'd1 || e3[0].u.insn[19:15] != 0);
    csr_wd3 <= csr_wd2; csr_wd4 <= csr_wd3;
  end
  csr_unit u_csr (
    .clk, .rst, .ra(e1[0].u.insn[31:20]), .rd(csr_rd), .we(csr_we), .wa(e3[0].u.insn[31:20]), .wd(csr_wd4),
    .trap(trap_q), .cause(cause_q), .epc(epc_q), .tval(tval_q), .mret(mret_q), .ncommit, .ev, .msip, .mtip, .meip, .mtime,
    .irq, .irq_cause, .mtvec, .mepc);

  // ============================================================ 仿真比对
  always_ff @(posedge clk) begin
    for (int i = 0; i < W; i++) begin
      trc[i].pc    <= e3[i].u.pc;
      trc[i].insn  <= e3[i].u.insn;
      trc[i].pend  <= e3[i].lng || e3[i].mm;
      trc[i].st    <= e3[i].u.is_store;
      trc[i].addr  <= ad3;
      trc[i].wdata <= st3.d;
      trc[i].mask  <= st3.m;
      trc[i].we    <= e3[i].u.rd_we;
      trc[i].rd    <= e3[i].u.rd;
      trc[i].data  <= r3m[i];
      trc[i].v     <= go3[i] && !rst;
    end
    trc_trap <= trap && !rst; trc_trap_pc <= trap_pc; trc_trap_cause <= trap_cause;
  end
  assign trc_lwb = lwb_wr && lwb_we;
  assign trc_lwb_rd = lwb_rd;
  assign trc_lwb_data = lwb_d;
endmodule
