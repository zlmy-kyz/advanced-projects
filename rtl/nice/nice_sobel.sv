// NICE 协处理器：3x3 卷积（默认 Sobel 边缘检测）+ 4 路 8 位点积
//
// 指令（custom-0，funct3 = {要写 rd, 用 rs1, 用 rs2}）：
//   funct7  名字   作用
//     0     cfg    rs1 = 宽 | 高 << 16，rs2 = 阈值（0 = 直接输出梯度大小）
//     1     addr   rs1 = 原图地址，rs2 = 结果地址（都按 4 字节对齐，两块不能重叠）
//     2     kern   rs1 = 系数 c0..c7（每个 4 位有符号），rs2[3:0] = c8，rs2[4] = 0 设 X 核 / 1 设 Y 核
//     3     run    rs1 = 从第几行开始，rs2 = 做几行；rd = 结果里非 0 像素的个数，参数不合法时 = 0xFFFFFFFF
//     4     dot4   rd = Σ 有符号(rs1 的第 i 字节) * 无符号(rs2 的第 i 字节)，3 拍，可以和 run 同时进行
//     5     cyc    rd = 上一次 run 的周期数
//
// run 执行中访存走 NICE 自己的访存通道，一次一个 32 位字（4 个像素）。
// 输出 = min(255, |Gx| + |Gy|)；阈值不为 0 时，大于等于阈值输出 255，否则 0。最外面一圈输出 0。
module nice_sobel import rv_pkg::*; #(parameter int MAXW = 320) (
  input  logic              clk, rst,
  input  logic              nice_req_valid,
  output logic              nice_req_ready,
  input  logic [31:0]       nice_req_inst, nice_req_rs1, nice_req_rs2,
  input  logic [ITAGW-1:0]  nice_req_itag,
  output logic              nice_rsp_valid,
  input  logic              nice_rsp_ready,
  output logic [31:0]       nice_rsp_rdat,
  output logic [ITAGW-1:0]  nice_rsp_itag,
  output logic              nice_mem_req_valid,
  input  logic              nice_mem_req_ready,
  output logic [31:0]       nice_mem_req_addr, nice_mem_req_wdata,
  output logic              nice_mem_req_read,
  output logic [3:0]        nice_mem_req_wmask,
  input  logic              nice_mem_rsp_valid,
  output logic              nice_mem_rsp_ready,
  input  logic [31:0]       nice_mem_rsp_rdata
);
  localparam int CA = $clog2(MAXW / 4 + 1);        // 列号（按字）的位宽
  // ---------------- 配置 ----------------
  logic [15:0] w, h;
  logic [10:0] thr;
  logic [31:0] src, dst;
  logic signed [1:0][8:0][3:0] k;                  // k[0] = X 核，k[1] = Y 核
  localparam logic [35:0] SOBEL_X = {4'sd1, 4'sd0, -4'sd1, 4'sd2, 4'sd0, -4'sd2, 4'sd1, 4'sd0, -4'sd1};   // c8..c0
  localparam logic [35:0] SOBEL_Y = {4'sd1, 4'sd2, 4'sd1, 4'sd0, 4'sd0, 4'sd0, -4'sd1, -4'sd2, -4'sd1};

  // ---------------- 请求译码 ----------------
  logic [2:0] fn;
  logic       acc, busy, quick, q_free, is_dot;
  assign fn     = nice_req_inst[27:25];
  assign is_dot = fn == 3'd4;
  assign quick  = fn != 3'd3;
  // 点积随时能收；其他指令等 run 结束
  assign nice_req_ready = is_dot ? q_free : (!busy && q_free);
  assign acc = nice_req_valid && nice_req_ready;

  always_ff @(posedge clk) begin
    if (rst) begin w <= '0; h <= '0; thr <= '0; src <= '0; dst <= '0; k <= {SOBEL_Y, SOBEL_X}; end
    else if (acc) case (fn)
      3'd0: begin w <= nice_req_rs1[15:0]; h <= nice_req_rs1[31:16]; thr <= |nice_req_rs2[31:11] ? 11'h7FF : nice_req_rs2[10:0]; end
      3'd1: begin src <= nice_req_rs1; dst <= nice_req_rs2; end
      3'd2: k[nice_req_rs2[4]] <= {nice_req_rs2[3:0], nice_req_rs1};
      default: ;
    endcase
  end

  // ---------------- 快指令：三级流水，结果进 4 项队列 ----------------
  logic [2:0]              qv;
  logic [2:0][ITAGW-1:0]   qt;
  logic signed [3:0][16:0] mp;
  logic signed [31:0]      dsum;
  logic                    qd1, qd2;
  logic [31:0]             qi1, qi2, cyc;
  (* use_dsp = "yes" *) logic signed [3:0][16:0] mp_c;     // 用 DSP：LUT 拼的乘法器级数多，操作数又是从核里远远送过来的
  always_comb for (int i = 0; i < 4; i++)
    mp_c[i] = 17'($signed(nice_req_rs1[8*i +: 8]) * $signed({1'b0, nice_req_rs2[8*i +: 8]}));
  always_ff @(posedge clk) begin
    qv <= rst ? '0 : {qv[1:0], acc && quick};
    qt <= {qt[1:0], nice_req_itag};
    mp <= mp_c;
    qd1 <= is_dot; qi1 <= fn == 3'd5 ? cyc : '0;
    dsum <= 32'($signed(mp[0])) + 32'($signed(mp[1])) + 32'($signed(mp[2])) + 32'($signed(mp[3]));
    qd2 <= qd1; qi2 <= qi1;
  end
  typedef struct packed { logic [ITAGW-1:0] t; logic [31:0] d; } rsp_t;
  rsp_t [3:0] rq;
  logic [1:0] rq_h, rq_t;
  logic [2:0] rq_n;
  logic       rq_pop, run_done, run_pop;
  rsp_t       run_rsp;
  assign q_free = rq_n + 3'(qv[0]) + 3'(qv[1]) < 3'd4;
  always_ff @(posedge clk) begin
    if (rst) begin rq_h <= '0; rq_t <= '0; rq_n <= '0; end
    else begin
      if (qv[1]) rq_t <= rq_t + 2'd1;
      if (rq_pop) rq_h <= rq_h + 2'd1;
      rq_n <= rq_n + 3'(qv[1]) - 3'(rq_pop);
    end
    if (qv[1]) rq[rq_t] <= '{t: qt[1], d: qd2 ? dsum : qi2};
  end
  // 响应：快指令优先，所以可以比更早的 run 先回来（靠 itag 区分）
  assign nice_rsp_valid = rq_n != 0 || run_done;
  assign nice_rsp_rdat  = rq_n != 0 ? rq[rq_h].d : run_rsp.d;
  assign nice_rsp_itag  = rq_n != 0 ? rq[rq_h].t : run_rsp.t;
  assign rq_pop  = rq_n != 0 && nice_rsp_ready;
  assign run_pop = rq_n == 0 && run_done && nice_rsp_ready;

  // ---------------- run 的控制 ----------------
  // 每个输出行：读入新的一行（边读边算，结果放进输出行缓冲），再把结果写回内存。
  // 读请求一发完就开始写，不等最后几个字回来；写到第几个字，就等第几个字算好
  typedef enum logic [2:0] { S_IDLE, S_CHECK, S_ROW, S_READ, S_WAIT, S_WRITE, S_DONE } st_e;
  st_e          st;
  logic [15:0]  row, last;                         // 当前输出行、最后一行 + 1
  logic [15:0]  lrow;                              // 正在读 / 下一个要读的原图行
  logic [1:0]   lb;                                // lrow 放进哪个行缓冲（lrow mod 3 轮换）
  logic [CA-1:0] wc, ra, rc, wa_q, od;             // 每行几个字、发出的读、收到的读、写回、算好了几个
  logic [31:0]  rptr, wptr;                        // 内存地址
  logic         border;                            // 第一行和最后一行：输出 0
  logic         calc;                              // 正在读的是第三行，边读边算
  logic [31:0]  nz, cycc;
  logic [2:0]   nz_i;                              // 上一拍写出的字里有几个非 0 像素，晚一拍加进 nz
  logic         rd_act;                            // 还有读的数据没回来
  logic         bad, bad_q;
  assign busy = st != S_IDLE;
  assign wc   = CA'(w >> 2);
  logic [31:0] e_src, e_dst;
  logic [19:0] p_wh, p_r, p_r1;                    // 宽*高、行*宽、(行-1)*宽
  logic [16:0] rsum;
  assign rsum = {1'b0, row} + {1'b0, last};        // S_CHECK 时 last 里是行数
  always_ff @(posedge clk) begin                   // 检查参数，打一拍
    p_wh  <= {10'd0, w[9:0]} * {10'd0, h[9:0]};
    p_r   <= {10'd0, row[9:0]} * {10'd0, w[9:0]};
    p_r1  <= p_r - 20'(w[9:0]);
    e_src <= src + 32'(p_wh);
    e_dst <= dst + 32'(p_wh);
    bad_q <= bad;
  end
  assign bad = w < 16'd4 || w > 16'(MAXW) || w[1:0] != 0 || h == 0 || h > 16'd1023 || src[1:0] != 0 || dst[1:0] != 0
            || src[31:RAM_AW] != RAM_BASE[31:RAM_AW] || dst[31:RAM_AW] != RAM_BASE[31:RAM_AW]
            || e_src > RAM_BASE + (32'd1 << RAM_AW) || e_dst > RAM_BASE + (32'd1 << RAM_AW)
            || rsum > {1'b0, h};
  logic [2:0]  chk;

  // 读行缓冲：3 行，每行 MAXW/4 个字
  logic [2:0][31:0] lq;
  for (genvar i = 0; i < 3; i++) begin : g_lb
    (* ram_style = "distributed" *) logic [31:0] mem [0:MAXW/4-1];
    always_ff @(posedge clk) if (nice_mem_rsp_valid && rd_act && lb == 2'(i)) mem[rc] <= nice_mem_rsp_rdata;
    assign lq[i] = mem[rc];
  end
  function automatic logic [1:0] inc3(input logic [1:0] v); inc3 = v == 2'd2 ? 2'd0 : v + 2'd1; endfunction

  // ---- 窗口：上一个字的最后一个像素、当前字、下一个字的第一个像素 ----
  logic [2:0][31:0] cur;                           // 三行的当前字（0 = 上面一行）
  logic [2:0][7:0]  prv;
  logic             s0_v, s0_first, s0_last;       // cur 有效并且右边的像素也到了
  logic [CA-1:0]    s0_c;
  logic             cur_v, cur_first;
  logic [CA-1:0]    cur_c;
  logic             flush;                         // 一行读完，补一拍把最后一个字推出去
  logic [2:0][31:0] nxt;
  logic             in_v;
  assign in_v = nice_mem_rsp_valid && calc && rd_act;
  always_comb begin
    nxt[0] = lq[inc3(lb)];                         // 最老的一行
    nxt[1] = lq[inc3(inc3(lb))];
    nxt[2] = nice_mem_rsp_rdata;
  end
  always_ff @(posedge clk) begin
    flush <= !rst && in_v && rc == wc - 1'b1;
    if (rst || st == S_ROW) cur_v <= 1'b0;
    else if (in_v || flush) begin
      cur_v <= in_v; cur <= nxt; cur_first <= rc == 0; cur_c <= rc;
      for (int r = 0; r < 3; r++) prv[r] <= cur[r][31:24];
    end
  end
  // ---- 第 0 级：排好每行 6 个像素；第 1 级：4 个 3x3 窗口乘系数 ----
  logic signed [1:0][3:0][8:0][12:0] m1;
  logic          v0, v1, vt, v2, v3, v4;
  logic [CA-1:0] c0, c1, ct, c2, c3, c4;
  logic [3:0]    z0, z1, zt, z2;                   // 左右边界的像素输出 0
  logic [2:0][5:0][7:0] px, px_q;
  always_comb for (int r = 0; r < 3; r++) begin
    px[r][0] = prv[r];
    for (int i = 0; i < 4; i++) px[r][i+1] = cur[r][8*i +: 8];
    px[r][5] = nxt[r][7:0];
  end
  always_ff @(posedge clk) begin
    v0 <= !rst && cur_v && (in_v || flush);
    c0 <= cur_c;
    z0 <= {flush, 2'b00, cur_first};
    px_q <= px;
    v1 <= v0 && !rst; c1 <= c0; z1 <= z0;
    for (int g = 0; g < 2; g++) for (int i = 0; i < 4; i++) for (int r = 0; r < 3; r++) for (int c = 0; c < 3; c++)
      m1[g][i][3*r+c] <= 13'($signed(k[g][3*r+c]) * $signed({1'b0, px_q[r][i+c]}));
  end
  // ---- 第 2 级：累加。先加每行的 3 个乘积（t 级），再把三行加起来 ----
  logic signed [1:0][3:0][15:0] s2;
  logic signed [1:0][3:0][2:0][14:0] s2_t;         // 每行 3 个乘积的和
  always_ff @(posedge clk) begin
    vt <= v1 && !rst; ct <= c1; zt <= z1;
    v2 <= vt && !rst; c2 <= ct; z2 <= zt;
    for (int g = 0; g < 2; g++) for (int i = 0; i < 4; i++) begin
      for (int r = 0; r < 3; r++)
        s2_t[g][i][r] <= 15'($signed(m1[g][i][3*r])) + 15'($signed(m1[g][i][3*r+1])) + 15'($signed(m1[g][i][3*r+2]));
      s2[g][i] <= 16'($signed(s2_t[g][i][0])) + 16'($signed(s2_t[g][i][1])) + 16'($signed(s2_t[g][i][2]));
    end
  end
  // ---- 第 3 级：|Gx| + |Gy| ----
  logic [3:0][16:0] mag, mag_c;
  logic [3:0]       z3;
  always_comb for (int i = 0; i < 4; i++) begin
    logic [15:0] ax, ay;
    ax = s2[0][i][15] ? -s2[0][i] : s2[0][i];
    ay = s2[1][i][15] ? -s2[1][i] : s2[1][i];
    mag_c[i] = {1'b0, ax} + {1'b0, ay};
  end
  always_ff @(posedge clk) begin v3 <= v2 && !rst; c3 <= c2; z3 <= z2; mag <= mag_c; end
  // ---- 第 4 级：阈值、饱和 ----
  logic [31:0] o4, o4_c;
  always_comb begin
    o4_c = '0;
    for (int i = 0; i < 4; i++) begin
      if (z3[i])          o4_c[8*i +: 8] = 8'd0;
      else if (thr != 0)  o4_c[8*i +: 8] = mag[i] >= 17'(thr) ? 8'd255 : 8'd0;
      else                o4_c[8*i +: 8] = |mag[i][16:8] ? 8'd255 : mag[i][7:0];
    end
  end
  always_ff @(posedge clk) begin v4 <= v3 && !rst; c4 <= c3; o4 <= o4_c; end
  // ---- 输出行缓冲 ----
  (* ram_style = "distributed" *) logic [31:0] obuf [0:MAXW/4-1];
  logic [31:0] ow;
  always_ff @(posedge clk) if (v4) obuf[c4] <= o4;
  assign ow = border ? '0 : obuf[wa_q];

  assign nice_mem_rsp_ready = 1'b1;
  assign nice_mem_req_valid = st == S_READ || (st == S_WRITE && (border || wa_q != od));
  assign nice_mem_req_read  = st == S_READ;
  assign nice_mem_req_addr  = st == S_READ ? rptr : wptr;
  assign nice_mem_req_wdata = ow;
  assign nice_mem_req_wmask = 4'hF;
  logic mgo;
  assign mgo = nice_mem_req_valid && nice_mem_req_ready;

  logic [15:0] need;                               // 这一输出行最后要读到的原图行
  logic        rlast;                              // 一行的最后一个字回来了
  assign need  = row + 16'd1;
  assign rlast = nice_mem_rsp_valid && rd_act && rc == wc - 1'b1;
  always_ff @(posedge clk) begin
    if (rst) begin st <= S_IDLE; run_done <= 1'b0; cycc <= '0; nz_i <= '0; rd_act <= 1'b0; end
    else begin
      cycc <= cycc + 32'd1;
      nz   <= nz + 32'(nz_i);
      nz_i <= (st == S_WRITE && mgo) ? 3'(|ow[7:0]) + 3'(|ow[15:8]) + 3'(|ow[23:16]) + 3'(|ow[31:24]) : 3'd0;
      if (run_pop) run_done <= 1'b0;
      if (nice_mem_rsp_valid && rd_act) rc <= rc + 1'b1;
      if (rlast) begin rd_act <= 1'b0; lrow <= lrow + 16'd1; lb <= inc3(lb); end
      if (v4) od <= od + 1'b1;
      case (st)
        S_IDLE: if (acc && fn == 3'd3) begin
          st <= S_CHECK; chk <= 3'd4; cycc <= 32'd1; nz <= '0;
          run_rsp.t <= nice_req_itag;
          row  <= |nice_req_rs1[31:16] ? 16'hFFFF : nice_req_rs1[15:0];
          last <= |nice_req_rs2[31:16] ? 16'hFFFF : nice_req_rs2[15:0];
        end
        S_CHECK: begin
          chk <= chk - 3'd1;
          if (chk == 0) begin
            if (bad_q) begin nz <= '1; st <= S_DONE; end
            else if (last == 0) st <= S_DONE;
            else st <= S_ROW;
            last <= row + last;
            lrow <= row == 0 ? 16'd0 : row - 16'd1; lb <= 2'd0;
            rptr <= src + (row == 0 ? 32'd0 : 32'(p_r1));
            wptr <= dst + 32'(p_r);
          end
        end
        S_ROW: begin                                // 开始一个输出行
          ra <= '0; rc <= '0; wa_q <= '0; od <= '0;
          border <= row == 0 || row == h - 16'd1;
          calc   <= lrow == need;
          st     <= (row == 0 || row == h - 16'd1) ? S_WRITE : S_READ;
          rd_act <= !(row == 0 || row == h - 16'd1);
        end
        S_READ: if (mgo) begin
          ra <= ra + 1'b1; rptr <= rptr + 32'd4;
          if (ra == wc - 1'b1) st <= calc ? S_WRITE : S_WAIT;
        end
        S_WAIT: if (rlast) st <= S_ROW;             // 只是把前面的行读进来，读完再读下一行
        S_WRITE: if (mgo) begin
          wa_q <= wa_q + 1'b1; wptr <= wptr + 32'd4;
          if (wa_q == wc - 1'b1) begin
            row <= row + 16'd1;
            st  <= row + 16'd1 == last ? S_DONE : S_ROW;
          end
        end
        default: begin run_done <= 1'b1; run_rsp.d <= nz + 32'(nz_i); cyc <= cycc; st <= S_IDLE; end
      endcase
    end
  end
endmodule
