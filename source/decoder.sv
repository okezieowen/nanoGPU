`timescale 1ns / 1ps
// ============================================================================
// INSTRUCTION MEMORY FORMAT (32-bit ISA)
// ============================================================================
//  MASTER OPCODE: instr[31:27]
//  00000 -> SADD:          Sc = Sa + Sb                        00000 xxx xxxx xxxx xxxx CCCC BBBB AAAA
//  00001 -> SSUB:          Sc = Sa - Rb                        00001 xxx xxxx xxxx xxxx CCCC BBBB AAAA
//  00010 -> SMUL:          Sc = Sa * Sb                        00010 xxx xxxx xxxx xxxx CCCC BBBB AAAA
//  00011 -> SDIV:          Sc = Sa / Sb                        00011 xxx xxxx xxxx xxxx CCCC BBBB AAAA
//  00100 -> SEXP:          Sc = exp(Sb)                        00100 xxx xxxx xxxx xxxx CCCC BBBB AAAA
//  00101 -> SMAX:          Sc = max(Sa, Sb)                    00101 xxx xxxx xxxx xxxx CCCC BBBB AAAA
//  00110 -> LDI:           Sc = KKKK KKKK                      00110 xxx xxxx xxxx xxxx CCCC KKKK KKKK
//  00111 -> MOV:           Sc = Sb                             00111 xxx xxxx xxxx xxxx CCCC BBBB xxxx
//  01000 -> VADD:          Vc = Va + Vb                        01000 xxx xxxx xxxx xxxx CCCC BBBB AAAA
//  01001 -> VSUB:          Vc = Va - Vb                        01001 xxx xxxx xxxx xxxx CCCC BBBB AAAA
//  01010 -> VMUL:          Vc = Va * Vb                        01010 xxx xxxx xxxx xxxx CCCC BBBB AAAA
//  01011 -> VDIV:          Vc = Va / Vb                        01011 xxx xxxx xxxx xxxx CCCC BBBB AAAA
//  01100 -> VEXP:          Vc = exp(Vb)                        01100 xxx xxxx xxxx xxxx CCCC BBBB AAAA
//  01101 -> VMAX:          Vc = max(Va, Vb)                    01101 xxx xxxx xxxx xxxx CCCC BBBB AAAA
//  01110 -> VREDUCE_MAX:   Sc = max(Vb[0],Vb[1],Vb[2],Vb[3])   01110 xxx xxxx xxxx xxxx CCCC BBBB xxxx
//  01111 -> VREDUCE_ADD:   Sc = Vb[0] + Vb[1] + Vb[2] + Vb[3]  01111 xxx xxxx xxxx xxxx CCCC BBBB xxxx
//  10000 -> SLD:           Sc = Mem[Sb]                        10000 xxx xxxx xxxx xxxx CCCC BBBB xxxx
//  10001 -> SST:           Mem[Sa] = Sb                        10001 xxx xxxx xxxx xxxx xxxx BBBB AAAA
//  10010 -> VLD:           Vc = Mem[Vb[0]]                     10010 xxx xxxx xxxx xxxx CCCC BBBB xxxx
//  10011 -> VST:           Mem[Vb[0]] = Va                     10011 xxx xxxx xxxx xxxx xxxx BBBB AAAA
//  10100 -> BCST:          Vc = {Sb, Sb, Sb, Sb}               10100 xxx xxxx xxxx xxxx CCCC BBBB xxxx
//  10101 -> BRnzp:         pc = pc + K                         10101 xxx xxxx xxxx xxxx Cnzp KKKK KKKK
//  11110 -> NOP:                                               11110 xxx xxxx xxxx xxxx Cxxx xxxx xxxx
//  11111 -> HALT:                                              11111 xxx xxxx xxxx xxxx Cxxx xxxx xxxx

module decoder #(
    parameter int NUM_REGS      = 16,
    parameter int REG_ADDR_BITS = $clog2(NUM_REGS),
    parameter int DATA_BITS     = 16,
    parameter int INSTR_BITS    =32
)(
    input  logic [INSTR_BITS-1:0]  instr,

    output logic [2:0] alu_op_mode,

    // Operation flags
    output logic vector_alu_operation,
    output logic scalar_broadcast_operation,
    output logic scalar_alu_operation,
    output logic vector_reduce_operation,
    output logic reg_mov,
    output logic load_immediate,
    output logic halt,

    // Memory access
    output logic mem_write,
    output logic mem_read,
    
    // What register type should the result of this op go into?
    output logic reg_type,

    output logic [REG_ADDR_BITS-1:0] reg_A_addr,
    output logic [REG_ADDR_BITS-1:0] reg_B_addr,
    output logic [REG_ADDR_BITS-1:0] reg_C_addr,
    output logic signed [DATA_BITS-1:0] immediate_value,

    // NZP
    output logic nzp_reg_write_en,
    output logic branch_instruction,
    output logic [2:0] nzp_cmp_value,
    output logic [7:0] immediate_address   
);
    localparam [4:0]
        // ALU operations
        SADD = 5'b00000,
        SSUB = 5'b00001,
        SMUL = 5'b00010,
        SDIV = 5'b00011,
        SEXP = 5'b00100,
        SMAX = 5'b00101,

        LDI = 5'b00110,
        MOV = 5'b00111,

        VADD    = 5'b01000,
        VSUB    = 5'b01001,  
        VMUL    = 5'b01010,
        VDIV    = 5'b01011,
        VEXP    = 5'b01100,
        VMAX    = 5'b01101,

        VREDUCE_MAX = 5'b01110,
        VREDUCE_ADD = 5'b01111,

        SLD = 5'b10000,
        SST = 5'b10001,
        VLD = 5'b10010,
        VST = 5'b10011,

        BCST    = 5'b10100,
        BRNZP   = 5'b10101,

        NOP = 5'b11110,
        HALT = 5'b11111;

    localparam logic SCALAR_REG = 1'b0;
    localparam logic VECTOR_REG = 1'b1;

    logic [4:0] op_code;

    always @(*) begin
        op_code     = instr[31:27];
        alu_op_mode = instr[29:27];
        
        // Defaults to prevent accidental latches
        vector_alu_operation        = '0;
        scalar_broadcast_operation  = '0;
        scalar_alu_operation        = '0;
        vector_reduce_operation     = '0;
        reg_mov                     = '0;
        load_immediate              = '0;
        reg_type                    = '0;
        halt                        = '0;
        
        reg_A_addr      = '0;
        reg_B_addr      = '0;
        reg_C_addr      = '0;
        immediate_value = '0;

        mem_read    = '0;
        mem_write   = '0;

        immediate_address   = '0;
        nzp_reg_write_en        = '0;
        nzp_cmp_value       = '0;
        branch_instruction  = '0;

        case (op_code)                         // Master Opcode
            SADD: begin
                scalar_alu_operation = 1'b1;
                nzp_reg_write_en = 1'b1;

                reg_type = SCALAR_REG;
                reg_A_addr  = instr[3:0];
                reg_B_addr  = instr[7:4];
                reg_C_addr  = instr[11:8];
            end

            SSUB: begin
                scalar_alu_operation = 1'b1;
                nzp_reg_write_en = 1'b1;

                reg_type = SCALAR_REG;
                reg_A_addr  = instr[3:0];
                reg_B_addr  = instr[7:4];
                reg_C_addr  = instr[11:8];
            end

            SMUL: begin
                scalar_alu_operation = 1'b1;
                nzp_reg_write_en = 1'b1;

                reg_type = SCALAR_REG;
                reg_A_addr  = instr[3:0];
                reg_B_addr  = instr[7:4];
                reg_C_addr  = instr[11:8];
            end

            SDIV: begin
                scalar_alu_operation = 1'b1;
                nzp_reg_write_en = 1'b1;

                reg_type = SCALAR_REG;
                reg_A_addr  = instr[3:0];
                reg_B_addr  = instr[7:4];
                reg_C_addr  = instr[11:8];
            end

            SEXP: begin
                scalar_alu_operation = 1'b1;
                nzp_reg_write_en = 1'b1;

                reg_type = SCALAR_REG;
                reg_A_addr  = instr[3:0];
                reg_B_addr  = instr[7:4];
                reg_C_addr  = instr[11:8];
            end

            SMAX: begin
                scalar_alu_operation = 1'b1;
                nzp_reg_write_en = 1'b1;

                reg_type = SCALAR_REG;
                reg_A_addr  = instr[3:0];
                reg_B_addr  = instr[7:4];
                reg_C_addr  = instr[11:8];
            end

            LDI: begin
                load_immediate = 1'b1;
                nzp_reg_write_en = 1'b1;

                reg_type = SCALAR_REG;
                reg_C_addr  = instr[11:8];

                immediate_value = $signed({instr[7:0], 8'h00});     // Integers only: -128 to 127
            end

            MOV: begin 
                reg_mov = 1'b1;

                reg_type = SCALAR_REG;
                reg_B_addr  = instr[7:4];
                reg_C_addr  = instr[11:8];
            end

            VADD: begin
                vector_alu_operation = 1'b1;

                reg_type = VECTOR_REG;
                reg_A_addr  = instr[3:0];
                reg_B_addr  = instr[7:4];
                reg_C_addr  = instr[11:8];
            end

            VSUB: begin
                vector_alu_operation = 1'b1;

                reg_type = VECTOR_REG;
                reg_A_addr  = instr[3:0];
                reg_B_addr  = instr[7:4];
                reg_C_addr  = instr[11:8];
            end

            VMUL: begin
                vector_alu_operation = 1'b1;

                reg_type     = VECTOR_REG;
                reg_A_addr      = instr[3:0];
                reg_B_addr      = instr[7:4];
                reg_C_addr      = instr[11:8];
            end

            VDIV: begin
                vector_alu_operation = 1'b1;

                reg_type = VECTOR_REG;
                reg_A_addr  = instr[3:0];
                reg_B_addr  = instr[7:4];
                reg_C_addr  = instr[11:8];
            end

            VEXP: begin
                vector_alu_operation = 1'b1;

                reg_type = VECTOR_REG;
                reg_A_addr  = instr[3:0];
                reg_B_addr  = instr[7:4];
                reg_C_addr  = instr[11:8];
            end

            VMAX: begin
                vector_alu_operation = 1'b1;
                
                reg_type = VECTOR_REG;
                reg_A_addr  = instr[3:0];
                reg_B_addr  = instr[7:4];
                reg_C_addr  = instr[11:8];
            end

            VREDUCE_ADD: begin
                vector_reduce_operation = 1'b1;
                nzp_reg_write_en = 1'b1;

                reg_type = SCALAR_REG;
                reg_B_addr  = instr[7:4];
                reg_C_addr  = instr[11:8];
            end

            VREDUCE_MAX: begin
                vector_reduce_operation = 1'b1;
                nzp_reg_write_en = 1'b1;

                reg_type = SCALAR_REG;
                reg_B_addr  = instr[7:4];
                reg_C_addr  = instr[11:8];
            end

            SST: begin
                mem_write = 1'b1;

                reg_type     = SCALAR_REG;
                reg_A_addr      = instr[3:0];
                reg_B_addr      = instr[7:4];
            end

            SLD: begin
                mem_read = 1'b1;

                reg_type     = SCALAR_REG;
                reg_B_addr      = instr[7:4];
                reg_C_addr      = instr[11:8];
            end

            VST: begin
                mem_write = 1'b1;

                reg_type     = VECTOR_REG;
                reg_A_addr      = instr[3:0];
                reg_B_addr      = instr[7:4];
            end

            VLD: begin
                mem_read = 1'b1;

                reg_type     = VECTOR_REG;
                reg_B_addr      = instr[7:4];
                reg_C_addr      = instr[11:8];
            end

            BCST: begin
                scalar_broadcast_operation = 1'b1;

                reg_type     = VECTOR_REG;
                reg_B_addr      = instr[7:4];
                reg_C_addr      = instr[11:8];
            end

            BRNZP: begin
                branch_instruction  = 1'b1;               // Enable branching
                nzp_cmp_value       = instr[10:8];        // Extract instruction address
                immediate_address   = instr[7:0];
            end

            NOP: begin
                // Do nothing
            end

            HALT: begin
                halt = 1'b1;
            end
        endcase
    end
endmodule