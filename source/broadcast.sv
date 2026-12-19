`timescale 1ns / 1ps

module broadcast #(
    parameter int DATA_BITS = 16,
    parameter int WARP_SIZE = 4

)(
    input   logic   signed [DATA_BITS-1:0] data_in,
    output  logic   signed [WARP_SIZE-1:0][DATA_BITS-1:0] data_out
);
    assign data_out = {data_in, data_in, data_in, data_in};
endmodule