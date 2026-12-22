// 译码一条指令（纯组合逻辑）。RV32IM + Zicsr + Zifencei + Zba + Zbb + Zbs，custom-0/1 给 NICE
module decoder import rv_pkg::*; (
  input  fb_t  e,
  output uop_t u
);
  logic [31:0] i;
  logic [6:0]  op, f7;
  logic [2:0]  f3;
  logic [4:0]  rd, rs1, rs2;
  logic        ill;
  assign i = e.insn;
  assign op = i[6:0]; assign f7 = i[31:25]; assign f3 = i[14:12];
  assign rd = i[11:7]; assign rs1 = i[19:15]; assign rs2 = i[24:20];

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

  always_comb begin
    u       = '0;
    u.pc    = e.pc;   u.insn = i;
    u.rd    = rd;     u.rs1  = rs1;   u.rs2 = rs2;
    u.f3    = f3;
    u.pred  = e.pred; u.meta = e.meta; u.pkt = e.pkt;
    u.alt   = e.pred ? e.pc + 32'd4 : e.tgt;            // 分支猜错以后去哪里
    u.imm   = {{20{i[31]}}, i[31:20]};
    u.alu.rsel = R_SUM;
    ill     = 1'b0;
    case (op)
      7'b0110111: begin u.is_alu = 1; u.rd_we = 1; u.b_imm = 1; u.imm = {i[31:12], 12'd0}; end            // lui
      7'b0010111: begin u.is_alu = 1; u.rd_we = 1; u.b_imm = 1; u.imm = e.tgt; end                        // auipc（F2 已经算好）
      7'b1101111: begin u.is_jal = 1; u.rd_we = 1; u.b_imm = 1; u.alt = e.pc + 32'd4; u.alu.rsel = R_LINK; end
      7'b1100111: begin u.is_jalr = 1; u.rd_we = 1; u.use1 = 1; u.b_imm = 1; u.alt = e.pc + 32'd4; u.alu.rsel = R_LINK; ill = f3 != 0; end
      7'b1100011: begin u.is_br = 1; u.use1 = 1; u.use2 = 1; u.alu.sub = 1; u.alu.uns = f3[1]; u.imm = e.tgt; u.is_sys = e.tgt[1]; ill = f3[2:1] == 2'b01; end   // 目标没对齐的分支单独发射
      7'b0000011: begin u.is_load = 1; u.rd_we = 1; u.use1 = 1; u.b_imm = 1; ill = f3 == 3'd3 || f3 >= 3'd6; end
      7'b0100011: begin u.is_store = 1; u.use1 = 1; u.use2 = 1; u.b_imm = 1; u.imm = {{20{i[31]}}, i[31:25], i[11:7]}; ill = f3 > 3'd2; end
      7'b0010011: begin
        u.is_alu = 1; u.rd_we = 1; u.use1 = 1; u.b_imm = 1;
        case (f3)
          3'd0: ;
          3'd2, 3'd3: begin u.alu.sub = 1; u.alu.uns = f3[0]; u.alu.rsel = R_MISC; end
          3'd4: begin u.alu.rsel = R_LOGIC; u.alu.lop = 2'd0; end
          3'd6: begin u.alu.rsel = R_LOGIC; u.alu.lop = 2'd1; end
          3'd7: begin u.alu.rsel = R_LOGIC; u.alu.lop = 2'd2; end
          3'd1: case (f7)
            7'b0000000: u.alu.rsel = R_SHIFT;
            7'b0010100: begin u.alu.rsel = R_LOGIC; u.alu.lop = 2'd1; u.alu.onehot = 1; end                       // bseti
            7'b0100100: begin u.alu.rsel = R_LOGIC; u.alu.lop = 2'd2; u.alu.onehot = 1; u.alu.invb = 1; end       // bclri
            7'b0110100: begin u.alu.rsel = R_LOGIC; u.alu.lop = 2'd0; u.alu.onehot = 1; end                       // binvi
            7'b0110000: case (rs2)
              5'd0, 5'd1, 5'd2: begin u.is_alu = 0; u.is_mul = 1; end                                              // clz ctz cpop
              5'd4: begin u.alu.rsel = R_MISC; u.alu.misc = 3'd2; end
              5'd5: begin u.alu.rsel = R_MISC; u.alu.misc = 3'd3; end
              default: ill = 1; endcase
            default: ill = 1; endcase
          default: case (f7)
            7'b0000000: begin u.alu.rsel = R_SHIFT; u.alu.right = 1; end
            7'b0100000: begin u.alu.rsel = R_SHIFT; u.alu.right = 1; u.alu.arith = 1; end
            7'b0100100: begin u.alu.rsel = R_MISC; u.alu.misc = 3'd1; u.alu.right = 1; end                        // bexti
            7'b0110000: begin u.is_alu = 0; u.is_mul = 1; end                                                      // rori
            7'b0010100: begin u.is_alu = 0; u.is_mul = 1; ill = rs2 != 5'd7; end                                   // orc.b
            7'b0110100: begin u.is_alu = 0; u.is_mul = 1; ill = rs2 != 5'd24; end                                  // rev8
            default: ill = 1; endcase
        endcase
      end
      7'b0110011: begin
        u.is_alu = 1; u.rd_we = 1; u.use1 = 1; u.use2 = 1;
        case ({f7, f3})
          {7'h00, 3'd0}: ;
          {7'h20, 3'd0}: u.alu.sub = 1;
          {7'h00, 3'd1}: u.alu.rsel = R_SHIFT;
          {7'h00, 3'd2}, {7'h00, 3'd3}: begin u.alu.sub = 1; u.alu.uns = f3[0]; u.alu.rsel = R_MISC; end
          {7'h00, 3'd4}: begin u.alu.rsel = R_LOGIC; u.alu.lop = 2'd0; end
          {7'h00, 3'd5}: begin u.alu.rsel = R_SHIFT; u.alu.right = 1; end
          {7'h20, 3'd5}: begin u.alu.rsel = R_SHIFT; u.alu.right = 1; u.alu.arith = 1; end
          {7'h00, 3'd6}: begin u.alu.rsel = R_LOGIC; u.alu.lop = 2'd1; end
          {7'h00, 3'd7}: begin u.alu.rsel = R_LOGIC; u.alu.lop = 2'd2; end
          {7'h10, 3'd2}: u.alu.sh = 2'd1;
          {7'h10, 3'd4}: u.alu.sh = 2'd2;
          {7'h10, 3'd6}: u.alu.sh = 2'd3;
          {7'h20, 3'd4}: begin u.alu.rsel = R_LOGIC; u.alu.lop = 2'd0; u.alu.invb = 1; end
          {7'h20, 3'd6}: begin u.alu.rsel = R_LOGIC; u.alu.lop = 2'd1; u.alu.invb = 1; end
          {7'h20, 3'd7}: begin u.alu.rsel = R_LOGIC; u.alu.lop = 2'd2; u.alu.invb = 1; end
          {7'h14, 3'd1}: begin u.alu.rsel = R_LOGIC; u.alu.lop = 2'd1; u.alu.onehot = 1; end
          {7'h24, 3'd1}: begin u.alu.rsel = R_LOGIC; u.alu.lop = 2'd2; u.alu.onehot = 1; u.alu.invb = 1; end
          {7'h34, 3'd1}: begin u.alu.rsel = R_LOGIC; u.alu.lop = 2'd0; u.alu.onehot = 1; end
          {7'h24, 3'd5}: begin u.alu.rsel = R_MISC; u.alu.misc = 3'd1; u.alu.right = 1; end
          {7'h04, 3'd4}: begin u.alu.rsel = R_MISC; u.alu.misc = 3'd4; u.use2 = 0; u.b_imm = 1; ill = rs2 != 0; end   // zext.h
          {7'h05, 3'd4}, {7'h05, 3'd5}, {7'h05, 3'd6}, {7'h05, 3'd7},                                                 // min minu max maxu
          {7'h30, 3'd1}, {7'h30, 3'd5}: begin u.is_alu = 0; u.is_mul = 1; end                                         // rol ror
          {7'h01, 3'd0}, {7'h01, 3'd1}, {7'h01, 3'd2}, {7'h01, 3'd3}: begin u.is_alu = 0; u.is_mul = 1; end
          {7'h01, 3'd4}, {7'h01, 3'd5}, {7'h01, 3'd6}, {7'h01, 3'd7}: begin u.is_alu = 0; u.is_div = 1; end
          default: ill = 1;
        endcase
      end
      7'b0001111: begin u.is_sys = 1; ill = f3 > 3'd1; end                                                            // fence fence.i
      7'b0001011, 7'b0101011: begin u.is_nice = 1; u.rd_we = f3[2]; u.use1 = f3[1]; u.use2 = f3[0]; end              // xd xs1 xs2
      7'b1110011: begin
        u.is_sys = 1;
        if (f3 == 3'd0) begin
          if (i == 32'h0000_0073)      begin u.exc = 1; u.cause = 6'd11; u.imm = '0; end
          else if (i == 32'h0010_0073) begin u.exc = 1; u.cause = 6'd3;  u.imm = e.pc; end
          else ill = !(i == 32'h3020_0073 || i == 32'h1050_0073);
        end else begin
          u.rd_we = 1; u.use1 = !f3[2]; u.b_imm = 1;
          u.imm   = f3[2] ? {27'd0, rs1} : 32'd0;
          ill     = f3 == 3'd4 || !csr_ok(i[31:20], f3[1:0] == 2'd1 || rs1 != 0);
        end
      end
      default: ill = 1;
    endcase
    if (u.is_jal && e.tgt[1]) begin u.exc = 1; u.cause = 6'd0; u.imm = e.tgt; end      // 跳转目标没有按 4 字节对齐
    if (ill)     begin u.exc = 1; u.cause = 6'd2; u.imm = i; end
    if (e.fault) begin u.exc = 1; u.cause = 6'd1; u.imm = e.pc; end
    if (u.exc) begin                                      // 异常：不做任何事，带着原因和 tval（放在 imm 里）往下走
      u.is_alu = 1; u.is_br = 0; u.is_jal = 0; u.is_jalr = 0; u.is_load = 0; u.is_store = 0; u.is_mul = 0; u.is_div = 0; u.is_nice = 0; u.is_sys = 0;
      u.rd_we = 0; u.use1 = 0; u.use2 = 0; u.b_imm = 1; u.alu = '0; u.alu.rsel = R_SUM;
    end
    if (rd == 0) u.rd_we = 0;
    if (!u.use1) u.rs1 = '0;
    if (!u.use2) u.rs2 = '0;
  end
endmodule
