## Introduction
Learn how a GPU core manages memory latency by switching between different warps and handling the resulting complexity. 

## Overview
GPUs were originally designed for graphics processing, but are now popularly used for running machine learning (ML) workloads. While the actual number crunching involved happens in the thousands of processing cores, the numbers to be crunched are held in a different location - the global memory. 

This dislocation introduces a memory access latency that constitutes one of the biggest bottlenecks in the life cycle of a GPU operation. The GPU cores can process data faster than the GPU can transport the data to the cores.  NanoGPU is a project that grew out of my curiosity to understand how memory latency in a GPU presents a significant bottleneck and how GPU kernels can be written to work around this limitation.  

I have written a deep dive about it here: [Building a GPU from Scratch to Understand Memory Latency](https://medium.com/@okezieowen/building-a-gpu-from-scratch-to-understand-memory-latency-791d3b22d7bf)

## Architecture
![Data flow](images/data_path.png)

The GPU has a single compute unit, as I found this was sufficient for a first version. The compute unit executes threads in groups of four using a scalar ALU for working on scalar data and a four lane vector ALU for working on vector data. Both scalar and vector ALUs interface directly with a scalar register bank and a vector register bank respectively. There is a broadcast unit that pushes data from a scalar register to a vector register and a reduction units that do the opposite.

The compute unit also has an LSU for managing data transfer between the registers and a global memory with configurable latency and bank conflict capability. The LSU has a load-store queue that buffers memory requests from the core in the event of a bank conflict. Memory latency means a data return from the global memory is an asynchronous event, hence the need for a register writeback manager with a queue buffer.

NanoGPU uses signed Q8.8 format for representing decimal numbers. Division and exponentiation are both implemented using look up tables.

## Scheduling and Execution
![Warp management and control flow](images/warp_management_and_control.png)

When a kernel is launched, the number of thread blocks and the number of thread per blocks are specified. Thread groups (warps) are admitted into residence based on available resources by an admitter module. 

Warps are scheduled for execution by a scheduler module in a round-robin fashion. A memory request (read/write) puts a warp to sleep and it can no longer be scheduled to execute instructions. When this request is completed, the warp is woken and can resume executing instructions. 

A warp context manager (WCM) is used to keep track of the state of warps (ready/asleep) and the resources available (occupied by a warp/free). Memory requests are tagged, so that, on completion, the WCM knows what warp to wake up.

## Instruction Set Architecture (ISA)
NanoGPU uses a custom 32-bit instruction set, with the 5-bit master opcode stored in `instr[31:27]`.

| Opcode | Instruction | Operation | 32-bit Encoding |
|---|---|---|---|
| `00000` | SADD | `Sc = Sa + Sb` | `00000 xxx xxxx xxxx xxxx CCCC BBBB AAAA` |
| `00001` | SSUB | `Sc = Sa - Sb` | `00001 xxx xxxx xxxx xxxx CCCC BBBB AAAA` |
| `00010` | SMUL | `Sc = Sa * Sb` | `00010 xxx xxxx xxxx xxxx CCCC BBBB AAAA` |
| `00011` | SDIV | `Sc = Sa / Sb` | `00011 xxx xxxx xxxx xxxx CCCC BBBB AAAA` |
| `00100` | SEXP | `Sc = exp(Sb)` | `00100 xxx xxxx xxxx xxxx CCCC BBBB AAAA` |
| `00101` | SMAX | `Sc = max(Sa, Sb)` | `00101 xxx xxxx xxxx xxxx CCCC BBBB AAAA` |
| `00110` | LDI | `Sc = KKKK KKKK` | `00110 xxx xxxx xxxx xxxx CCCC KKKK KKKK` |
| `00111` | MOV | `Sc = Sb` | `00111 xxx xxxx xxxx xxxx CCCC BBBB xxxx` |
| `01000` | VADD | `Vc = Va + Vb` | `01000 xxx xxxx xxxx xxxx CCCC BBBB AAAA` |
| `01001` | VSUB | `Vc = Va - Vb` | `01001 xxx xxxx xxxx xxxx CCCC BBBB AAAA` |
| `01010` | VMUL | `Vc = Va * Vb` | `01010 xxx xxxx xxxx xxxx CCCC BBBB AAAA` |
| `01011` | VDIV | `Vc = Va / Vb` | `01011 xxx xxxx xxxx xxxx CCCC BBBB AAAA` |
| `01100` | VEXP | `Vc = exp(Vb)` | `01100 xxx xxxx xxxx xxxx CCCC BBBB AAAA` |
| `01101` | VMAX | `Vc = max(Va, Vb)` | `01101 xxx xxxx xxxx xxxx CCCC BBBB AAAA` |
| `01110` | VREDUCE_MAX | `Sc = max(Vb[0], Vb[1], Vb[2], Vb[3])` | `01110 xxx xxxx xxxx xxxx CCCC BBBB xxxx` |
| `01111` | VREDUCE_ADD | `Sc = Vb[0] + Vb[1] + Vb[2] + Vb[3]` | `01111 xxx xxxx xxxx xxxx CCCC BBBB xxxx` |
| `10000` | SLD | `Sc = Mem[Sb]` | `10000 xxx xxxx xxxx xxxx CCCC BBBB xxxx` |
| `10001` | SST | `Mem[Sa] = Sb` | `10001 xxx xxxx xxxx xxxx xxxx BBBB AAAA` |
| `10010` | VLD | `Vc = Mem[Vb[0]]` | `10010 xxx xxxx xxxx xxxx CCCC BBBB xxxx` |
| `10011` | VST | `Mem[Vb[0]] = Va` | `10011 xxx xxxx xxxx xxxx xxxx BBBB AAAA` |
| `10100` | BCST | `Vc = {Sb, Sb, Sb, Sb}` | `10100 xxx xxxx xxxx xxxx CCCC BBBB xxxx` |
| `10101` | BRnzp | `pc = K` | `10101 xxx xxxx xxxx xxxx Cnzp KKKK KKKK` |
| `11110` | NOP | No operation | `11110 xxx xxxx xxxx xxxx Cxxx xxxx xxxx` |
| `11111` | HALT | Halt warp execution | `11111 xxx xxxx xxxx xxxx Cxxx xxxx xxxx` |

### Mnemonics
- `AAAA`: Source register A (4 bits)
- `BBBB`: Source register B (4 bits)
- `CCCC`: Destination register C (4 bits)
- `KKKK KKKK`: 8-bit immediate or branch target. When used for immediate, only positive integers can be represented.
- `nzp`: Negative, zero, positive branch condition bits
- `x`: Unused or don't-care bits
- `S`: Scalar register
- `V`: Vector register

## Benchmark: offline vs. online softmax
I have written two kernels: one for online softmax and another for offline softmax. Both can be found in  `kernels/`.

Kernel pseudocode for offline softmax implementation:
```asm
// INITIALIZATION
[00] LDI S0, -128         ; Load min Q8.8 value in running max register
[01] LDI S1, 0            ; Initialize denominator to 0
[02] LDI S2, 8            ; Initialize vector length to 8
[03] LDI S4, 0            ; Load start address of vector group in global memory
[04] LDI S7, 32           ; Load in base memory address of result
[05] LDI S6, 0            ; Initialize loop counter to 0
[06] SMUL S3, S14, S2     ; BLOCK_ID * VEC_LEN
[07] SADD S3, S3, S4      ; Get base address for each vector: VEC_START_ADD + (BLOCK_ID * VEC_LEN)
[08] BCST V0, S3          ; Broadcast base address for each vector into vector reg
[09] VADD V0, V13, V0     ; Get base address for each thread using lane id

// PASS 1: FIND GLOBAL MAXIMUM
// MAX_LOOP, PC = 10

// Calculate max
[10] VLD V3, Mem[V0]      ; Load vector from global memory
[11] VREDUCE_MAX S5, V3   ; Get max element for current vector chunk
[12] SMAX S0, S0, S5      ; Update running max: max(old max, chunk max)

// Evaluate loop condition
[13] LDI S5, 1            ; Load 1 for counter increment
[14] SADD S6, S6, S5      ; Increment loop counter by 1
[15] VADD V0, V0, V15     ; Increment memory pointer by BLOCK_DIM
[16] SMUL S5, S6, S15     ; Get number of elements processed: loop counter * BLOCK_DIM
[17] SSUB S5, S5, S2      ; Elements remaining? (i.e, is num_processed - VEC_LEN negative?)
[18] BRn 10               ; Branch to address 10 if elements are remaining
// PASS 1 END

[19] LDI S6, 0            ; Zero out loop counter

// Get memory address to read from
[20] SMUL S3, S14, S2     ; BLOCK_ID * VEC_LEN
[21] SADD S3, S3, S4      ; Get base address for each vector: VEC_START_ADD + (BLOCK_ID * VEC_LEN)
[22] BCST V0, S3          ; Broadcast base address for each vector into vector reg
[23] VADD V0, V13, V0     ; Get base address for each thread using lane id

// PASS 2: CALCULATE GLOBAL DENOMINATOR
// DENOM_LOOP, PC = 24

// Calculate denominator
[24] VLD V3, Mem[V0]      ; Load vector from global memory
[25] BCST V2, S0          ; Broadcast global maximum
[26] VSUB V3, V3, V2      ; Offset the elements of the vector by the max
[27] VEXP V3, V3          ; Exponentiate offset vector
[28] VREDUCE_ADD S5, V3   ; Get denominator for current vector chunk
[29] SADD S1, S1, S5      ; Update global denominator

// Evaluate loop condition
[30] LDI S5, 1            ; Load 1 for counter increment
[31] SADD S6, S6, S5      ; Increment loop counter by 1
[32] VADD V0, V0, V15     ; Increment memory pointer by BLOCK_DIM
[33] SMUL S5, S6, S15     ; Get number of elements processed: loop counter * BLOCK_DIM
[34] SSUB S5, S5, S2      ; Elements remaining? (i.e, is num_processed - VEC_LEN negative?)
[35] BRn 24               ; Branch to address 24 if elements are remaining
// PASS 2 END

// PASS 3 SETUP
[36] LDI S6, 0            ; Zero out loop counter

// Get memory address to read from
[37] SMUL S3, S14, S2     ; BLOCK_ID * VEC_LEN
[38] SADD S3, S3, S4      ; Get base address for each vector: VEC_START_ADD + (BLOCK_ID * VEC_LEN)
[39] BCST V0, S3          ; Broadcast base address for each vector into vector reg
[40] VADD V0, V13, V0     ; Get base address for each thread using lane id

// Get memory address to write to
[41] SMUL S3, S14, S2     ; BLOCK_ID * VEC_LEN
[42] SADD S3, S3, S7      ; Get base address for each vector: RESULT_START_ADD + (BLOCK_ID * VEC_LEN)
[43] BCST V1, S3          ; Broadcast base address for each vector into vector reg
[44] VADD V1, V13, V1     ; Get base address for each thread using lane id

// PASS 3: NORMALIZE AND STORE
// NORM_LOOP, PC = 45

[45] VLD V3, Mem[V0]      ; Load vector from global memory

// Rescale and exponentiate
[46] BCST V2, S0          ; Broadcast global maximum
[47] VSUB V3, V3, V2      ; Adjust each element by global maximum
[48] VEXP V3, V3          ; Exponentiate vector
[49] BCST V2, S1          ; Broadcast global denominator
[50] VDIV V4, V3, V2      ; Divide vector by denominator

[51] VST Mem[V1], V4      ; Write result to global memory

// Evaluate loop condition
[52] LDI S5, 1            ; Load 1 for counter increment
[53] SADD S6, S6, S5      ; Increment loop counter by 1
[54] SMUL S5, S6, S15     ; Get number of elements processed: loop counter * BLOCK_DIM
[55] SSUB S5, S5, S2      ; We done? (i.e, is num_processed - VEC_LEN negative?)
[56] VADD V0, V0, V15     ; Increment next chunk pointer by BLOCK_DIM
[57] VADD V1, V1, V15     ; Increment result address pointer by BLOCK_DIM
[58] BRn 45               ; Branch to address 45 if we are not done
[59] HALT                 ; Oh we done done
```
Kernel pseudocode for online softmax implementation:
```asm
[00] LDI S0, -128          ; Load min Q8.8 value in running max register
[01] LDI S1, 0             ; Initialize denominator to 0
[02] LDI S2, VEC_LEN       ; Initialize vector length to 8
[03] LDI S4, 0x00          ; Load start address of vector group in global memory
[04] LDI S7, 0x20          ; Load in base memory address of result
[05] SMUL S3, S14, S2      ; BLOCK_ID * VEC_LEN
[06] SADD S3, S3, S4       ; Get base address for each vector: VEC_START_ADD + (BLOCK_ID * VEC_LEN)
[07] BCST V1, S3           ; Broadcast base address for each vector into vector reg
[08] VADD V0, V13, V1      ; Get base address for each thread using lane id

// LOOP START
// Calculate max
[09] MOV S5, S0            ; Back up current max
[10] VLD V3, Mem[V0]       ; Load vector from global memory
[11] VREDUCE_MAX S0, V3    ; Get max element for each vector
[12] MAX S0, S5, S0        ; new_max = max(old max, new_max)

// Calculate denominator
[13] SSUB S5, S5, S0       ; delta = old_max - new_max
[14] SEXP S5, S5           ; scaling_factor = exp(delta)
[15] SMUL S1, S1, S5       ; Scale previous denominator
[16] BCST V2, S0           ; Broadcast max from scalar to vector register
[17] VSUB V3, V3, V2       ; Offset the elements of the vector by the max
[18] VEXP V3, V3           ; Exponentiate offset vector
[19] VREDUCE_ADD S5, V3    ; Get new denominator
[20] SADD S1, S5, S1       ; Update denominator

// Evaluate loop condition
[21] LDI S5, 0x01          ; Load 1 for counter increment
[22] SADD S6, S5, S6       ; Increment loop counter by 1
[23] VADD V0, V15, V0      ; Increment memory pointer by BLOCK_DIM
[24] SMUL S5, S6, S15      ; Get number of elements processed: loop counter * BLOCK_DIM
[25] SSUB S5, S5, S2       ; Elements remaining? (i.e, is num_processed - VEC_LEN negative?)
[26] Brn 0x09              ; Branch to address 9 if elements are remaining
// LOOP END

[27] LDI S6, 0x00          ; Zero out loop counter

// NORMALIZATION LOOP START
// Get memory address to read from
[28] SMUL S3, S14, S2      ; BLOCK_ID * VEC_LEN
[29] SADD S3, S3, S4       ; Get base address for each vector: VEC_START_ADD + (BLOCK_ID * VEC_LEN)
[30] BCST V0, S3           ; Broadcast base address for each vector into vector reg
[31] VADD V0, V13, V0      ; Get base address for each thread using lane id

// Get memory address to write to
[32] SMUL S3, S14, S2      ; BLOCK_ID * VEC_LEN
[33] SADD S3, S3, S7       ; Get base address for each vector: VEC_START_ADD + (BLOCK_ID * VEC_LEN)
[34] BCST V1, S3           ; Broadcast base address for each vector into vector reg
[35] VADD V1, V13, V1      ; Get base address for each thread using lane id

// Load vector chunk from global memory

[36] VLD V3, Mem[V0]       ; Load vector from global memory

// Rescale and exponentiate
[37] BCST V2, S0           ; Broadcast global maximum
[38] VSUB V3, V3, V2       ; Adjust each element by global maximum
[39] VEXP V3, V3           ; Exponentiate vector
[40] BCST V2, S1           ; Broadcast global denominator
[41] VDIV V4, V3, V2       ; Divide vector by denominator

// Write result back to global memory

[42] VST Mem[V1], V4       ; Write result to global memory

// Evaluate loop condition
[43] LDI S5, 0x01          ; Load 1 for counter increment
[44] SADD S6, S5, S6       ; Increment loop counter by 1
[45] SMUL S5, S6, S15      ; Get number of elements processed: loop counter * BLOCK_DIM
[46] SSUB S5, S5, S2       ; We done? (i.e, is num_processed - VEC_LEN negative?)
[47] VADD V0, V15, V0      ; Increment next chunk pointer by BLOCK_DIM
[48] VADD V1, V15, V1      ; Increment result address pointer by BLOCK_DIM
[49] Brn 0x24              ; Branch to address 36 if we are not done
[50] HALT                  ; Oh we done done
```
The testbench launches four thread blocks, each processing one 8-element input vector. Both kernels run on the same hardware configuration (memory latency is set to 6 cycles) and input data.

| Metric | Offline softmax | Online softmax |
|---|---:|---:|
| Passes over input | 3 | 2 |
| Simulated cycles | 452 | 388 |
| Instructions issued | 380 | 332 |
| Vector loads | 24 | 16 |
| Vector stores | 8 | 8 |
| No-issue cycles | 71 | 55 |

In this test, online softmax reduced vector loads by 33.33% and simulated execution cycles by 14.16% (1.165× speedup). The improvement comes from updating the running maximum and denominator during the first pass, avoiding a separate pass to compute the denominator.

## Repo file system
```text
nanoGPU/
├── source/                 # SystemVerilog compute and memory modules
├── test_bench/             # GPU simulation and benchmark testbench
├── kernels/                # Offline and online softmax instruction memories
├── lut/                    # Exponential and reciprocal lookup data
├── resources/              # Supporting calculations
├── run.sh                  # Compile and run the benchmark
├── gpu_signals.gtkw        # GTKWave signal configuration
├── gpu_benchmark.vcd       # Example simulation waveform
└── gpu_sim                 # Included compiled simulator output
```

## Running the simulation
The design was developed and tested in WSL/Linux using [Icarus Verilog](https://steveicarus.github.io/iverilog/) (`iverilog` and `vvp`). GTKWave is optional for waveform inspection.

Install the simulator on Ubuntu/WSL:

```bash
sudo apt update
sudo apt install iverilog
```

Clone the repository and run the benchmark **from the repository root**:

```bash
git clone https://github.com/okezieowen/nanoGPU.git
cd nanoGPU
bash run.sh
```

`run.sh` compiles the SystemVerilog source and testbench, runs `vvp`, and prints the results of **both** softmax kernels. The testbench loads the instruction files from `kernels/` and writes `gpu_benchmark.vcd`.

To inspect waveforms (with GTKWave installed and a graphical display available):

```bash
gtkwave gpu_benchmark.vcd gpu_signals.gtkw
```

## Results
Both kernels yielded the same softmax outputs for our batch of four logit vectors. The global memory layout can be seen in the screenshot below, showing the logit vectors and the resulting softmax vectors. The difference can be seen in the 'effort' needed to compute the softmax.

Here is the data memory showing the input logit vectors in bank 0 and the computed softmax results store in bank 1.
![Data memory](images/data_memory.png)

The performance for the offline softmax implementation is shown in the screenshot below. All four thread blocks - each with a single warp - are done executing in 452 cycles. 24 memory load instructions were issued and 8 memory write instructions were issued. There were 71 cycles during which no instructions were issued - this corresponds to cycles where a warp was put to sleep after a memory request.
![Offline softmax metrics](images/offline_softmax_metrics.png)

The performance for the online softmax implementation is shown in the screenshot below. Here, we can see the first, second, third and fourth admitted warps take 363 cycles, 367 cycles, 375 cycles and 383 cycles to finish executing the kernel. Again, this is because the second, third and fourth warps will experience longer queued loads due to bank conflicts. We also see that we issued 16 memory load requests, because we are able to stream the data and directly compute and readjust the running sum and running maximum on the fly.
![Online softmax metrics](images/online_softmax_metrics.png)



## Design scope and limitations
NanoGPU is pretty barebones, since it was designed for learning and architectural experimentation. It has has the following limitations:

- It models one compute unit and one shared four-lane datapath, so we cannot have true warp-execution parallelism.
- Even though provision is made in the WCM to track active/inactive threads, thread divergence is not supported in the hardware logic.
- While NanoGPU allows each thread to compute an independent memory address, it ultimately assumes that memory accesses are coalesced.
- There is no general-purpose inter-warp shared-memory subsystem. Cooperation and information exchange can only happen between threads in a warp through scalar registers, reduction and broadcast units.
- Q8.8 arithmetic limits dynamic range and introduces quantization and approximation errors.

## Version

The initial implementation is identified by the **`v1.0`** Git tag.

## Author

Okezie Okoye — [GitHub](https://github.com/okezieowen)

