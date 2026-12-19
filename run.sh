
#!/bin/bash

rm -f gpu_sim gpu.vcd

# Compile and capture output messages
compile_output=$(
    iverilog -g2012 -Wall -s tb_gpu -o gpu_sim \
    source/gpu.sv \
    source/admitter.sv \
    source/scheduler.sv \
    source/wcm.sv \
    source/program_counter.sv \
    source/instr_mem.sv \
    source/decoder.sv \
    source/alu.sv \
    source/broadcast.sv \
    source/reg_wb_mgr.sv \
    source/scalar_regs.sv \
    source/vector_regs.sv \
    source/lsu.sv \
    source/controller.sv \
    source/data_mem.sv \
    source/address_parser.sv \
    test_bench/tb_gpu.sv \
    2>&1 # Route compiler warnings to stdout
     )

compile_status=$?

# Comment out if we do not want to see any compiler output. Suggest leaving on for error tracking.
if [ -n "$compile_output" ]; then
    echo "$compile_output"
fi

# Halts script execution if compilation fails
if [ "$compile_status" -ne 0 ]; then
    echo "Compilation failed. Check error trace."
    exit 1
fi

# Run simulation
vvp gpu_sim || exit 1

# Open waveforms with signal file
# gtkwave gpu_benchmark.vcd gpu_signals.gtkw
