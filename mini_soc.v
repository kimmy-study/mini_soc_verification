`timescale 1ns/1ps

// ============================================================
// 1. Boot ROM：存放 CPU 上电后要执行的软件固件（32 条指令）
// ============================================================
module boot_rom (
  input  wire [4:0]  pc,
  output wire [31:0] instr
);
  reg [31:0] mem [0:31];
  assign instr = mem[pc];
endmodule

// ============================================================
// 2. 极简 32 位 CPU：支持 6 条真实指令（LUI/ADDI/SW/LW/BNE/HALT）
//    指令格式：[31:28]操作码 | [27:24]目标寄存器rd | [23:20]源寄存器rs | [15:0]立即数
// ============================================================
module tiny_cpu (
  input  wire        clk,
  input  wire        rst_n,
  // 取指接口（连 Boot ROM）
  output reg  [4:0]  pc,
  input  wire [31:0] instr,
  // 数据总线主接口（Master，连片上互连）
  output reg         bus_req,
  output reg         bus_we,
  output reg  [31:0] bus_addr,
  output reg  [31:0] bus_wdata,
  input  wire [31:0] bus_rdata,
  input  wire        bus_ready
);
  localparam S_FETCH = 1'b0, S_BUS = 1'b1;

  reg        state;
  reg [31:0] r [0:3];   // 4 个通用寄存器：r0 恒为 0，r1~r3 自由使用
  reg [1:0]  lw_rd;

  wire [3:0]  op  = instr[31:28];
  wire [1:0]  rd  = instr[25:24];
  wire [1:0]  rs  = instr[21:20];
  wire [15:0] imm = instr[15:0];

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      pc <= 5'd0; state <= S_FETCH;
      bus_req <= 1'b0; bus_we <= 1'b0; bus_addr <= 32'd0; bus_wdata <= 32'd0;
      lw_rd <= 2'd0;
      r[0] <= 32'd0; r[1] <= 32'd0; r[2] <= 32'd0; r[3] <= 32'd0;
    end else if (state == S_FETCH) begin
      case (op)
        4'h1: begin // LUI：把 16 位立即数放进高 16 位
          if (rd != 2'd0) r[rd] <= {imm, 16'h0000};
          pc <= pc + 5'd1;
        end
        4'h2: begin // ADDI：r[rd] = r[rs] + imm
          if (rd != 2'd0) r[rd] <= r[rs] + {16'h0000, imm};
          pc <= pc + 5'd1;
        end
        4'h3: begin // SW：向总线地址 r[rs] 写入数据 r[rd]
          bus_req <= 1'b1; bus_we <= 1'b1;
          bus_addr <= r[rs]; bus_wdata <= r[rd];
          state <= S_BUS;
        end
        4'h4: begin // LW：从总线地址 r[rs] 读数据到 r[rd]
          bus_req <= 1'b1; bus_we <= 1'b0;
          bus_addr <= r[rs]; lw_rd <= rd;
          state <= S_BUS;
        end
        4'h5: begin // BNE：如果 r[rd] != r[rs]，跳转到新 PC
          if (r[rd] != r[rs]) pc <= instr[4:0];
          else                pc <= pc + 5'd1;
        end
        4'hF: pc <= pc;          // HALT：停机
        default: pc <= pc + 5'd1;
      endcase
    end else begin // S_BUS：等待总线从设备应答
      if (bus_ready) begin
        if (!bus_we && lw_rd != 2'd0) r[lw_rd] <= bus_rdata;
        bus_req <= 1'b0; bus_we <= 1'b0;
        pc <= pc + 5'd1;
        state <= S_FETCH;
      end
    end
  end
endmodule

// ============================================================
// 3. 片上 SRAM（64 x 32-bit，挂在地址 0x0000_0000）
// ============================================================
module sram (
  input  wire        clk,
  input  wire        sel,
  input  wire        req,
  input  wire        we,
  input  wire [31:0] addr,
  input  wire [31:0] wdata,
  output wire [31:0] rdata
);
  reg [31:0] mem [0:63];
  assign rdata = mem[addr[7:2]]; // 32 位按字节编址，右移 2 位取字索引

  always @(posedge clk) begin
    if (sel && req && we) mem[addr[7:2]] <= wdata;
  end
endmodule

// ============================================================
// 4. SoC 顶层：把 CPU、ROM、SRAM 通过总线地址译码器拼成完整芯片
// ============================================================
module mini_soc (
  input wire clk,
  input wire rst_n
);
  wire [4:0]  pc;
  wire [31:0] instr;
  wire        bus_req, bus_we;
  wire [31:0] bus_addr, bus_wdata, bus_rdata, sram_rdata;

  // --- 片上总线地址译码器（Address Decoder）---
  wire sram_sel  = (bus_addr[31:16] == 16'h0000); // 0x0000_xxxx -> SRAM
  wire ctrl_sel  = (bus_addr[31:16] == 16'h2000); // 0x2000_xxxx -> SIM_CTRL
  wire bus_ready = 1'b1;

  // 读数据多路复用（Mux）
  assign bus_rdata = sram_sel ? sram_rdata : 32'h0000_0000;

  boot_rom u_rom (.pc(pc), .instr(instr));

  tiny_cpu u_cpu (
    .clk(clk), .rst_n(rst_n),
    .pc(pc), .instr(instr),
    .bus_req(bus_req), .bus_we(bus_we),
    .bus_addr(bus_addr), .bus_wdata(bus_wdata),
    .bus_rdata(bus_rdata), .bus_ready(bus_ready)
  );

  sram u_sram (
    .clk(clk), .sel(sram_sel), .req(bus_req), .we(bus_we),
    .addr(bus_addr), .wdata(bus_wdata), .rdata(sram_rdata)
  );
endmodule
