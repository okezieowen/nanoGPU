
`timescale 1ns / 1ps

module instr_mem #(
    parameter int INSTR_MEM_DEPTH = 256,
    parameter int INSTR_MEM_ADDR_BITS = $clog2(INSTR_MEM_DEPTH),
    parameter int INSTR_BITS = 32
)(
    input  logic [INSTR_MEM_ADDR_BITS-1:0] instr_addr,
    output logic [INSTR_BITS-1:0] instr
);

    logic [INSTR_BITS-1:0] mem_array [0:INSTR_MEM_DEPTH-1];

    // // Initialize instruction memory with NOP instructions
    // initial begin
    //     for (int i = 0; i < INSTR_MEM_DEPTH; i++) begin
    //         mem_array[i] = {5'b11110, {(INSTR_BITS-5){1'b0}}};
    //     end
    // end
    
    // Asynchronous instruction fetch
    assign instr = mem_array[instr_addr];
endmodule
