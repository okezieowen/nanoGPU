`timescale 1ns/1ps

module address_parser #(
    parameter int NUM_BANKS     = 4,
    parameter int NUM_ROWS      = 8,

    parameter int DATA_BITS    = 16,
    parameter int MEM_BITS     = 64,
    parameter int NUM_SUBWORDS  = MEM_BITS / DATA_BITS,

    parameter int BANK_BITS     = $clog2(NUM_BANKS),
    parameter int ROW_BITS      = $clog2(NUM_ROWS),
    parameter int SUBWORD_BITS  = $clog2(NUM_SUBWORDS),
    parameter int BYTE_BITS     = $clog2(DATA_BITS / 8),

    parameter int MEM_ADDR_BITS = BANK_BITS + ROW_BITS + SUBWORD_BITS + BYTE_BITS
    // parameter int MEM_ADDR_BITS   = BANK_BITS + ROW_BITS + SUBWORD_BITS
) (
    input logic [DATA_BITS-1:0] data_in,
    input logic mem_read,
    input logic mem_write,

    output logic [MEM_ADDR_BITS-1:0] address_out
);
    always @(*) begin
        // Default
        address_out = '0;

        if (mem_read || mem_write) begin
            address_out = MEM_ADDR_BITS'(data_in[15:8]); // Max address is 8'b01111_1111 = 127
        end
    end
endmodule