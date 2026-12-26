// RV32I reference model (instruction set simulator).
// Assumptions: separate instruction/data memories, reset PC = 0

typedef struct {
  bit [31:0] pc;
  bit        reg_we;
  bit [4:0]  rd;
  bit [31:0] rd_value;
  bit        mem_we;
  bit [31:0] mem_addr;  // byte address
  bit [31:0] mem_data; 
  bit [3:0]  mem_strb;
  bit        illegal;   // unsupported or unknown instruction
} commit_t;

class rv32i_ref_model;
  bit [31:0] pc;
  bit [31:0] regs[32];
  bit [31:0] imem[int unsigned];  // indexed by word address
  bit [31:0] dmem[int unsigned];

  function void reset();
    pc = 0;
    foreach (regs[i]) regs[i] = 0;
    dmem.delete();
  endfunction

  function void load_program(bit [31:0] prog[$]);
    imem.delete();
    foreach (prog[i]) imem[i] = prog[i];
  endfunction

  // alt selects SUB instead of ADD, and SRA instead of SRL
  function bit [31:0] alu(bit [2:0] f3, bit alt, bit [31:0] a, bit [31:0] b);
    bit [31:0] r;
    case (f3)
      3'b000: if (alt) r = a - b; else r = a + b;
      3'b001: r = a << b[4:0];
      3'b010: r = ($signed(a) < $signed(b)) ? 32'd1 : 32'd0;
      3'b011: r = (a < b) ? 32'd1 : 32'd0;
      3'b100: r = a ^ b;
      3'b101: if (alt) r = $signed(a) >>> b[4:0]; else r = a >> b[4:0];
      3'b110: r = a | b;
      3'b111: r = a & b;
    endcase
    return r;
  endfunction

  function commit_t step();
    commit_t c;
    bit [31:0] instr, a, b, next_pc, addr, word, result;
    bit [31:0] imm_i, imm_s, imm_b, imm_u, imm_j;
    bit [6:0]  opcode, f7;
    bit [2:0]  f3;
    bit [4:0]  rd;
    bit        wr, taken;

    // Fetch
    instr = imem.exists(pc >> 2) ? imem[pc >> 2] : 32'h0;

    // Decode
    opcode = instr[6:0];
    rd     = instr[11:7];
    f3     = instr[14:12];
    f7     = instr[31:25];
    a      = regs[instr[19:15]];
    b      = regs[instr[24:20]];
    imm_i  = {{20{instr[31]}}, instr[31:20]};
    imm_s  = {{20{instr[31]}}, instr[31:25], instr[11:7]};
    imm_b  = {{19{instr[31]}}, instr[31], instr[7], instr[30:25], instr[11:8], 1'b0};
    imm_u  = {instr[31:12], 12'b0};
    imm_j  = {{11{instr[31]}}, instr[31], instr[19:12], instr[20], instr[30:21], 1'b0};

    c.pc    = pc;
    next_pc = pc + 4;

    // Execute
    case (opcode)
      7'b0110111: begin wr = 1; result = imm_u; end       // LUI
      7'b0010111: begin wr = 1; result = pc + imm_u; end  // AUIPC
      7'b1101111: begin                                   // JAL
        wr = 1; result = pc + 4; next_pc = pc + imm_j;
      end
      7'b1100111: begin                                   // JALR
        if (f3 != 0) c.illegal = 1;
        else begin
          wr = 1; result = pc + 4; next_pc = (a + imm_i) & ~32'h1;
        end
      end
      7'b1100011: begin                                   // Branches
        case (f3)
          3'b000: taken = (a == b);
          3'b001: taken = (a != b);
          3'b100: taken = ($signed(a) <  $signed(b));
          3'b101: taken = ($signed(a) >= $signed(b));
          3'b110: taken = (a <  b);
          3'b111: taken = (a >= b);
          default: c.illegal = 1;
        endcase
        if (taken) next_pc = pc + imm_b;
      end
      7'b0000011: begin                                   // Loads
        addr = a + imm_i;
        word = dmem.exists(addr >> 2) ? dmem[addr >> 2] : 32'h0;
        word = word >> (8 * addr[1:0]);
        wr = 1;
        case (f3)
          3'b010: result = word;                          // LW
          default: begin wr = 0; c.illegal = 1; end
        endcase
      end
      7'b0100011: begin                                   // Stores
        addr = a + imm_s;
        c.mem_we = 1;
        case (f3)
          3'b010: c.mem_strb = 4'b1111;                   // SW
          default: begin c.mem_we = 0; c.illegal = 1; end
        endcase
        if (c.mem_we) begin
          c.mem_addr = addr;
          c.mem_data = b << (8 * addr[1:0]);
          word = dmem.exists(addr >> 2) ? dmem[addr >> 2] : 32'h0;
          for (int i = 0; i < 4; i++)
            if (c.mem_strb[i]) word[8*i +: 8] = c.mem_data[8*i +: 8];
          dmem[addr >> 2] = word;
        end
      end
      7'b0010011: begin                                   // ALU immediate
        if ((f3 == 3'b001 && f7 != 0) ||
            (f3 == 3'b101 && f7 != 0 && f7 != 7'b0100000))
          c.illegal = 1;
        else begin
          wr = 1;
          result = alu(f3, (f3 == 3'b101) && f7[5], a, imm_i);
        end
      end
      7'b0110011: begin                                   // ALU register
        if (f7 == 0 || (f7 == 7'b0100000 && (f3 == 0 || f3 == 3'b101))) begin
          wr = 1;
          result = alu(f3, f7[5], a, b);
        end
        else c.illegal = 1;
      end
      default: c.illegal = 1;                             // includes ECALL/EBREAK
    endcase

    // Write back (x0 is never written)
    if (wr && rd != 0) begin
      regs[rd]   = result;
      c.reg_we   = 1;
      c.rd       = rd;
      c.rd_value = result;
    end

    pc = next_pc;
    return c;
  endfunction
endclass

module tb_datapath_pp;

    logic clk, reset;

    logic [31:0] debug_instr;
    logic [31:0] debug_PC;

    logic [31:0] debug_Write_Data_Mem;
    logic [31:0] debug_Data_Adr_Mem;
    logic [31:0] debug_Read_Data_Mem;
    logic        debug_mem_write;
    logic [31:0] debug_out;

    logic        debug_stall;
    logic [1:0]  debug_fwd_a;
    logic [1:0]  debug_fwd_b;
    logic        debug_redirect;

    logic        debug_valid;

    datapath_pipelined dut (
        .clk             (clk),
        .rst_n           (reset),

        .debug_instr     (debug_instr),
        .debug_PC        (debug_PC),

        .debug_Write_Data_Mem (debug_Write_Data_Mem),
        .debug_Data_Adr_Mem   (debug_Data_Adr_Mem),
        .debug_Read_Data_Mem  (debug_Read_Data_Mem),
        .debug_mem_write      (debug_mem_write),
        .debug_out            (debug_out),

        .debug_stall     (debug_stall),
        .debug_redirect  (debug_redirect),
        .debug_fwd_a     (debug_fwd_a),
        .debug_fwd_b     (debug_fwd_b),

        .debug_valid     (debug_valid)
    );

    initial clk = 0;
    always #1 clk = ~clk;


    rv32i_ref_model model;
    logic [63:0]    store_q[$];
    int             retired = 0;

    initial begin
        bit [31:0] words[256];
        bit [31:0] prog[$];

        $readmemh("prog_pipeline.mem", words);
        foreach(words[i]) begin
            prog.push_back(words[i]);
        end

        model = new();
        model.load_program(prog);
        model.reset();

    end

    int errors = 0;
    
    // sample on negedge, when the pipeline registers are stable
    always @(negedge clk) begin
        if(!reset) begin
            if(dut.debug_mem_write === 1'b1) begin
                store_q.push_back({dut.debug_Data_Adr_Mem, dut.debug_Write_Data_Mem});
            end

            if(dut.mem_wb.valid === 1'b1) begin 
                commit_t      c;
                logic [31:0]  pc;
                logic         we;
                c    = model.step();
                pc   = dut.mem_wb.pc_plus_4 - 32'd4;
                we   = dut.mem_wb.reg_write && dut.mem_wb.rd_addr != 5'd0;
                retired++;

                if(c.illegal) begin
                    $display("FAIL [model]: illegal instruction at pc = 0x%08h", c.pc);
                    errors++;
                end

                if(pc != c.pc) begin
                    $display("FAIL [model pc]: dut = 0x%08h  ref = 0x%08h", pc, c.pc);
                    errors++;
                end

                if(we !== c.reg_we || ( c.reg_we && (dut.mem_wb.rd_addr !== c.rd || dut.wb_data !== c.rd_value))) begin
                    $display("FAIL [model reg] pc=0x%08h: dut we = %0b addr = x%0d data = 0x%08h, ref we = %0b addr = x%0d data = 0x%08h",
                                            c.pc,             we,    dut.mem_wb.rd_addr, dut.wb_data, c.reg_we, c.rd, c.rd_value);
                    errors++;
                end

                if(c.mem_we) begin
                    if(store_q.size() == 0) begin
                        $display("FAIL [model store] pc = 0x%08h: dut did nt write", c.pc);
                        errors++;
                    end
                    else begin
                        logic [63:0] s;
                        s = store_q.pop_front();
                        if(s !== {c.mem_addr, c.mem_data}) begin
                            $display("FAIL [model store] pc = 0x%08h: dut [0x%08h] = 0x%08h, ref [0x%08h] = 0x%08h", c.pc, s[63:32], s[31:0], c.mem_addr, c.mem_data);
                            errors++;
                        end
                    end
                end

            end

        end
    end

    localparam int HALT_PC = 656;   // (last line - 1)x4

    initial begin
        for (int i = 0; i < 32; i++) dut.u_register_file.registers[i] = 32'd0;

        reset = 1;
        @(negedge clk);
        reset = 0;

        wait (dut.pc >= HALT_PC);
        repeat (10) @(posedge clk);

        if (retired == 0 || store_q.size() != 0) begin
            $display("FAIL [end]: retired=%0d, unmatched stores=%0d", retired, store_q.size());
            errors++;
        end

        if (errors == 0) $display("=== ALL TESTS PASSED (%0d instructions) ===", retired);
        else             $display("=== %0d ERROR(S) ===", errors);
        $finish;
    end

    initial begin
        #20000;
        $display("FAIL [timeout]: pc=0x%08h", dut.pc);
        $finish;
    end

endmodule
