// 译码（纯组合逻辑）。RV32IM + Zicsr + Zifencei + Zba + Zbb + Zbs，custom-0/1 给 NICE
// 操作码大类、读哪几个源、写不写目的在 F1 已经预译码好（rv_pkg 里的 predec、preflag）。结果分两半，各一个模块：
//   dec_flags：发射要用的标志。当拍还要进相关性比较，所以只有一级：每个标志最多 6 个输入；
//   dec_rest ：其余字段，只写进取指缓冲，按指令分类写。
module dec_flags import rv_pkg::*; (
  input  pf_t         f,
  input  logic        we,
  input  logic [4:0]  rd, rs1, rs2,          // 不读的源是 0
  output uc_t         c
);
  always_comb begin
    c = '0;
    c.rd = rd; c.rs1 = rs1; c.rs2 = rs2; c.rd_we = we; c.b_imm = f.bim;
    c.is_br = f.br; c.is_jal = f.jal; c.is_jalr = f.jalr; c.is_load = f.ld; c.is_store = f.st; c.is_nice = f.nice; c.is_sys = f.sy;
    c.is_alu = (f.op && f.oa) || (f.opi && (!f.im || f.ix)) || f.am;
    c.is_mul = (f.op && f.om) || (f.opi && f.im && !f.ix);
    c.is_div = f.op && f.od;
    c.la  = (f.op && f.ol) || (f.opi && (f.il || f.ix)) || f.lm;
    c.lb  = (f.op && f.ol) || (f.opi && (f.il || f.ix)) || f.ls;
    c.ls  = (f.op && f.oh) || (f.opi && (f.ih || f.ix)) || f.lm;
    c.m2  = f.op && f.o2;
    c.shr = f.op && f.os;
    c.mem = f.mem; c.brj = f.brj; c.jr = f.jr;
    c.lng = f.nice || (f.op && f.od);
    c.p0  = f.sy || f.nice || (f.op && f.o0);
    c.nsm = (f.op && f.os0) || (f.opi && f.ns) || f.jr;
  end
endmodule

module dec_rest import rv_pkg::*; (
  input  fb_t  e,
  output up_t  p
);
  logic [31:0] i;
  logic [6:0]  f7;
  logic [2:0]  f3;
  logic [4:0]  rs2;
  pd_t         d;
  assign i = e.insn; assign f7 = i[31:25]; assign f3 = i[14:12]; assign rs2 = i[24:20];
  assign d = e.pd;

  // 存在哪些 CSR；写只读 CSR 是非法指令
  function automatic logic csr_ok(input logic [11:0] n, input logic wen);
    logic ok;
    case (n)
      12'h300, 12'h301, 12'h304, 12'h305, 12'h310, 12'h320, 12'h340, 12'h341, 12'h342, 12'h343, 12'h344,
      12'hF11, 12'hF12, 12'hF13, 12'hF14, 12'hF15,
      12'hC00, 12'hC01, 12'hC02, 12'hC80, 12'hC81, 12'hC82: ok = 1'b1;
      default: ok = (n[11:5] == 7'b1011_000 || n[11:5] == 7'b1011_100) ? (n[4:0] != 5'd1)       // mcycle(h)/minstret(h)/mhpmcounter
                  : (n[11:5] == 7'b0011_001) ? (n[4:0] >= 5'd3) : 1'b0;                         // mhpmevent
    endcase
    csr_ok = ok && !(wen && n[11:10] == 2'b11);
  endfunction

  // ---------------- 没有的指令 ----------------
  logic ill, ecall, ebreak;
  always_comb begin
    logic f00, f01, f04, f05, f10, f14, f20, f24, f30, f34, ill_op, ill_opi, ill_sys;
    f00 = f7 == 7'h00; f01 = f7 == 7'h01; f04 = f7 == 7'h04; f05 = f7 == 7'h05; f10 = f7 == 7'h10;
    f14 = f7 == 7'h14; f20 = f7 == 7'h20; f24 = f7 == 7'h24; f30 = f7 == 7'h30; f34 = f7 == 7'h34;
    ill_op  = !(f00 || f01 || (f20 && (f3 == 3'd0 || f3[2])) || (f10 && f3[0] == 1'b0 && f3 != 3'd0) || (f05 && f3[2])
             || ((f14 || f34) && f3 == 3'd1) || ((f24 || f30) && f3[1:0] == 2'd1) || (f04 && f3 == 3'd4 && rs2 == 5'd0));
    ill_opi = (f3 == 3'd1 && !(f00 || f14 || f24 || f34 || (f30 && rs2 < 5'd6 && rs2 != 5'd3)))
           || (f3 == 3'd5 && !(f00 || f20 || f24 || f30 || (f14 && rs2 == 5'd7) || (f34 && rs2 == 5'd24)));
    ecall   = d.sys && i[31:7] == 25'h000_0000;
    ebreak  = d.sys && i[31:7] == 25'h000_2000;
    ill_sys = f3 == 3'd0 ? !(ecall || ebreak || i[31:7] == 25'h060_4000 || i[31:7] == 25'h020_A000)      // mret wfi
                         : f3 == 3'd4 || !csr_ok(i[31:20], f3[1:0] == 2'd1 || i[19:15] != 5'd0);
    ill = i[1:0] != 2'b11 || !(|{d.lui, d.auipc, d.jal, d.jalr, d.br, d.ld, d.st, d.opi, d.op, d.nice, d.fen, d.sys}) || (d.jalr && f3 != 3'd0) || (d.br && f3[2:1] == 2'b01) || (d.ld && (f3 == 3'd3 || f3 >= 3'd6)) || (d.st && f3 > 3'd2)
       || (d.opi && ill_opi) || (d.op && ill_op) || (d.fen && f3 > 3'd1) || (d.sys && ill_sys);
  end

  // ---------------- 其余字段 ----------------
  alu_t a;
  always_comb begin
    a = '0;
    a.rsel = R_SUM;
    if (d.jal || d.jalr) a.rsel = R_LINK;
    if (d.br) begin a.sub = 1; a.uns = f3[1]; end
    if (d.opi) case (f3)
      3'd0: ;
      3'd2, 3'd3: begin a.sub = 1; a.uns = f3[0]; a.rsel = R_MISC; end
      3'd4: begin a.rsel = R_LOGIC; a.lop = 2'd0; end
      3'd6: begin a.rsel = R_LOGIC; a.lop = 2'd1; end
      3'd7: begin a.rsel = R_LOGIC; a.lop = 2'd2; end
      3'd1: case (f7)
        7'h00: a.rsel = R_SHIFT;
        7'h30: if (rs2[2]) begin a.rsel = R_MISC; a.misc = rs2[0] ? 2'd2 : 2'd1; end         // sext.b sext.h
        default: ; endcase
      default: case (f7)
        7'h00: begin a.rsel = R_SHIFT; a.right = 1; end
        7'h20: begin a.rsel = R_SHIFT; a.right = 1; a.arith = 1; end
        default: ; endcase
    endcase
    if (d.op) case ({f7, f3})
      {7'h20, 3'd0}: a.sub = 1;
      {7'h00, 3'd1}: a.rsel = R_SHIFT;
      {7'h00, 3'd2}, {7'h00, 3'd3}: begin a.sub = 1; a.uns = f3[0]; a.rsel = R_MISC; end
      {7'h00, 3'd4}: begin a.rsel = R_LOGIC; a.lop = 2'd0; end
      {7'h00, 3'd5}: begin a.rsel = R_SHIFT; a.right = 1; end
      {7'h20, 3'd5}: begin a.rsel = R_SHIFT; a.right = 1; a.arith = 1; end
      {7'h00, 3'd6}: begin a.rsel = R_LOGIC; a.lop = 2'd1; end
      {7'h00, 3'd7}: begin a.rsel = R_LOGIC; a.lop = 2'd2; end
      {7'h10, 3'd2}: a.sh = 2'd1;
      {7'h10, 3'd4}: a.sh = 2'd2;
      {7'h10, 3'd6}: a.sh = 2'd3;
      {7'h20, 3'd4}: begin a.rsel = R_LOGIC; a.lop = 2'd0; a.invb = 1; end
      {7'h20, 3'd6}: begin a.rsel = R_LOGIC; a.lop = 2'd1; a.invb = 1; end
      {7'h20, 3'd7}: begin a.rsel = R_LOGIC; a.lop = 2'd2; a.invb = 1; end
      {7'h04, 3'd4}: begin a.rsel = R_MISC; a.misc = 2'd3; end                               // zext.h
      default: ;
    endcase
    p.pc = e.pc; p.c8 = &e.pc[PKB-1:2]; p.insn = i; p.alu = a; p.pred = e.pred; p.meta = e.meta; p.pkt = e.pkt;
    if (d.lui)                             p.imm = {i[31:12], 12'd0};
    else if (d.auipc || d.jal || d.br)     p.imm = e.tgt;                                     // pc + 立即数，F2 已经算好
    else if (d.st)                         p.imm = {{20{i[31]}}, i[31:25], i[11:7]};
    else if (d.sys)                        p.imm = 32'd0;                                      // CSR 指令送出 rs1 + 0；立即数的那几条在写 CSR 时直接从指令里取
    else                                   p.imm = {{20{i[31]}}, i[31:20]};
    // 异常只打标记，其他字段照旧：照常发射，到 E3 一定被取消，同组后面的也跟着取消。tval 在 E2 按原因取
    p.exc   = e.fault || (d.jal && i[21]) || ill || ecall || ebreak;          // jal 立即数第 1 位是 1 = 目标没有按 4 字节对齐
    p.cause = e.fault ? 6'd1 : ill ? 6'd2 : ecall ? 6'd11 : ebreak ? 6'd3 : 6'd0;
  end
endmodule
