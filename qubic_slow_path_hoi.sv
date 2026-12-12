module qubic_slow_path_hoi #(
    parameter int AXI_ADDR_WIDTH   = 8,
    parameter int AXI_DATA_WIDTH   = 32,
    parameter int CMD_ADDR_WIDTH   = 12,
    parameter int ENV_ADDR_WIDTH   = 12,
    parameter int ACC_FIFO_DEPTH   = 2048,
    parameter int ACQ_FIFO_DEPTH   = 1024
)(
    input  logic                        clk,
    input  logic                        rst_n,

    // AXI4-Lite Write Channels
    input  logic [AXI_ADDR_WIDTH-1:0]   s_axil_awaddr,
    input  logic                        s_axil_awvalid,
    output logic                        s_axil_awready,
    input  logic [AXI_DATA_WIDTH-1:0]   s_axil_wdata,
    input  logic [AXI_DATA_WIDTH/8-1:0] s_axil_wstrb,
    input  logic                        s_axil_wvalid,
    output logic                        s_axil_wready,
    output logic [1:0]                  s_axil_bresp,
    output logic                        s_axil_bvalid,
    input  logic                        s_axil_bready,

    // AXI4-Lite Read Channels
    input  logic [AXI_ADDR_WIDTH-1:0]   s_axil_araddr,
    input  logic                        s_axil_arvalid,
    output logic                        s_axil_arready,
    output logic [AXI_DATA_WIDTH-1:0]   s_axil_rdata,
    output logic [1:0]                  s_axil_rresp,
    output logic                        s_axil_rvalid,
    input  logic                        s_axil_rready,

    // Sequencer Control Outputs
    output logic                        seq_start,
    output logic                        seq_abort,
    output logic                        auto_fb_en,
    output logic [15:0]                 cfg_num_shots,
    output logic [31:0]                 cfg_shot_period,
    output logic [CMD_ADDR_WIDTH-1:0]   cfg_cmd_count,

    // Fast-Path QEC Configuration Outputs
    output logic signed [31:0]          cfg_state_threshold,
    output logic [15:0]                 cfg_cooldown_cycles,
    output logic [15:0]                 cfg_lut_pulse_id_ground,
    output logic [15:0]                 cfg_lut_pulse_id_excited,
    output logic [31:0]                 cfg_fb_carrier_phase_inc,
    output logic [15:0]                 cfg_fb_pulse_length,

    // Sequencer Status Inputs
    input  logic                        seq_busy,
    input  logic                        seq_done,
    input  logic [15:0]                 shots_completed,

    // Envelope BRAM Write Port (to signal_generator)
    output logic                        env_wr_en,
    output logic [ENV_ADDR_WIDTH-1:0]   env_wr_addr,
    output logic signed [15:0]          env_wr_i,
    output logic signed [15:0]          env_wr_q,

    // Command BRAM Write Port (to qubic_cmd_sequencer)
    output logic                        cmd_wr_en,
    output logic [CMD_ADDR_WIDTH-1:0]   cmd_wr_addr,
    output logic [127:0]                cmd_wr_data,

    // Readout Stream Input (from quantum_fast_path -> Acc Buffer)
    input  logic [63:0]                 s_axis_acc_tdata,
    input  logic                        s_axis_acc_tvalid,

    // Oscilloscope Probe Inputs (from quantum_fast_path -> Acq Buffer)
    input  logic [31:0]                 probe_adc_sample,
    input  logic [31:0]                 probe_dlo_sample,
    input  logic [31:0]                 probe_dac_sample,
    input  logic                        probe_valid
);

    // Internal Handshake & Staging Signals
    logic [AXI_ADDR_WIDTH-1:0] awaddr_latched;
    logic                      aw_en;
    wire                       slv_reg_wren = s_axil_awready && s_axil_awvalid &&
                                              s_axil_wready  && s_axil_wvalid;

    // =========================================================================
    // Block 1: AXI4-Lite Write Handshake
    // =========================================================================
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            s_axil_awready <= 1'b0;
            s_axil_wready  <= 1'b0;
            s_axil_bvalid  <= 1'b0;
            s_axil_bresp   <= 2'b00;
            aw_en          <= 1'b1;
            awaddr_latched <= '0;
        end else begin
            if (!s_axil_awready && s_axil_awvalid && s_axil_wvalid && aw_en) begin
                s_axil_awready <= 1'b1;
                s_axil_wready  <= 1'b1;
                awaddr_latched <= s_axil_awaddr;
                aw_en          <= 1'b0;
            end else begin
                s_axil_awready <= 1'b0;
                s_axil_wready  <= 1'b0;
                if (s_axil_awready && s_axil_wready) begin
                    s_axil_bvalid <= 1'b1;
                end else if (s_axil_bvalid && s_axil_bready) begin
                    s_axil_bvalid <= 1'b0;
                    aw_en         <= 1'b1;
                end
            end
        end
    end

    // =========================================================================
    // Block 2: Register File & Auto-Incrementing BRAM Loaders
    // =========================================================================
    logic                      clear_fifos;
    logic [1:0]                acq_source_sel;
    logic                      acq_arm;
    logic [ENV_ADDR_WIDTH-1:0] env_ptr;
    logic [CMD_ADDR_WIDTH-1:0] cmd_ptr;
    logic [31:0]               cmd_w0, cmd_w1, cmd_w2;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            seq_start                <= 1'b0;
            seq_abort                <= 1'b0;
            clear_fifos              <= 1'b0;
            auto_fb_en               <= 1'b1;
            cfg_num_shots            <= 16'd1000;
            cfg_shot_period          <= 32'd50_000;
            cfg_cmd_count            <= '0;
            cfg_state_threshold      <= 32'sd0;
            cfg_cooldown_cycles      <= 16'd100;
            cfg_lut_pulse_id_ground  <= 16'h0000;
            cfg_lut_pulse_id_excited <= 16'h0001;
            cfg_fb_carrier_phase_inc <= 32'd0;
            cfg_fb_pulse_length      <= 16'd16;
            acq_source_sel           <= 2'b00;
            acq_arm                  <= 1'b0;
            env_ptr                  <= '0;
            env_wr_en                <= 1'b0;
            env_wr_addr              <= '0;
            env_wr_i                 <= '0;
            env_wr_q                 <= '0;
            cmd_ptr                  <= '0;
            cmd_w0                   <= '0;
            cmd_w1                   <= '0;
            cmd_w2                   <= '0;
            cmd_wr_en                <= 1'b0;
            cmd_wr_addr              <= '0;
            cmd_wr_data              <= '0;
        end else begin
            seq_start   <= 1'b0;
            seq_abort   <= 1'b0;
            clear_fifos <= 1'b0;
            env_wr_en   <= 1'b0;
            cmd_wr_en   <= 1'b0;

            if (slv_reg_wren) begin
                case (awaddr_latched[7:2])
                    6'h00: begin
                        seq_start   <= s_axil_wdata[0];
                        seq_abort   <= s_axil_wdata[1];
                        clear_fifos <= s_axil_wdata[2];
                        auto_fb_en  <= s_axil_wdata[3];
                    end
                    6'h02: cfg_num_shots            <= s_axil_wdata[15:0];
                    6'h03: cfg_shot_period          <= s_axil_wdata;
                    6'h04: cfg_cmd_count            <= s_axil_wdata[CMD_ADDR_WIDTH-1:0];
                    6'h05: cfg_state_threshold      <= s_axil_wdata;
                    6'h06: cfg_cooldown_cycles      <= s_axil_wdata[15:0];
                    6'h07: begin
                        cfg_lut_pulse_id_excited <= s_axil_wdata[15:0];
                        cfg_lut_pulse_id_ground  <= s_axil_wdata[31:16];
                    end
                    6'h08: begin
                        acq_source_sel <= s_axil_wdata[1:0];
                        acq_arm        <= s_axil_wdata[2];
                    end
                    6'h09: env_ptr <= s_axil_wdata[ENV_ADDR_WIDTH-1:0];
                    6'h0A: begin
                        env_wr_en   <= 1'b1;
                        env_wr_addr <= env_ptr;
                        env_wr_i    <= s_axil_wdata[31:16];
                        env_wr_q    <= s_axil_wdata[15:0];
                        env_ptr     <= env_ptr + 1'b1;
                    end
                    6'h0B: cmd_ptr <= s_axil_wdata[CMD_ADDR_WIDTH-1:0];
                    6'h0C: cmd_w0  <= s_axil_wdata;
                    6'h0D: cmd_w1  <= s_axil_wdata;
                    6'h0E: cmd_w2  <= s_axil_wdata;
                    6'h0F: begin
                        cmd_wr_en   <= 1'b1;
                        cmd_wr_addr <= cmd_ptr;
                        cmd_wr_data <= {s_axil_wdata, cmd_w2, cmd_w1, cmd_w0};
                        cmd_ptr     <= cmd_ptr + 1'b1;
                    end
                    6'h13: cfg_fb_carrier_phase_inc <= s_axil_wdata;
                    6'h14: cfg_fb_pulse_length      <= s_axil_wdata[15:0];
                    default: ;
                endcase
            end
        end
    end

    // =========================================================================
    // Block 3: Acc Buffer & Acq Buffer Circular FIFOs
    // =========================================================================
    localparam int ACC_PTR_W = $clog2(ACC_FIFO_DEPTH);
    logic [63:0]        acc_mem [0:ACC_FIFO_DEPTH-1];
    logic [ACC_PTR_W:0] acc_wr_ptr, acc_rd_ptr;
    logic               acc_pop;

    wire        acc_empty = (acc_wr_ptr == acc_rd_ptr);
    wire        acc_full  = (acc_wr_ptr[ACC_PTR_W] != acc_rd_ptr[ACC_PTR_W]) &&
                            (acc_wr_ptr[ACC_PTR_W-1:0] == acc_rd_ptr[ACC_PTR_W-1:0]);
    wire [63:0] acc_head  = acc_mem[acc_rd_ptr[ACC_PTR_W-1:0]];

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n || clear_fifos) begin
            acc_wr_ptr <= '0;
            acc_rd_ptr <= '0;
        end else begin
            if (s_axis_acc_tvalid && !acc_full) begin
                acc_mem[acc_wr_ptr[ACC_PTR_W-1:0]] <= s_axis_acc_tdata;
                acc_wr_ptr <= acc_wr_ptr + 1'b1;
            end
            if (acc_pop && !acc_empty) begin
                acc_rd_ptr <= acc_rd_ptr + 1'b1;
            end
        end
    end

    localparam int ACQ_PTR_W = $clog2(ACQ_FIFO_DEPTH);
    logic [31:0]        acq_mem [0:ACQ_FIFO_DEPTH-1];
    logic [ACQ_PTR_W:0] acq_wr_ptr, acq_rd_ptr;
    logic               acq_pop;
    logic [31:0]        selected_probe;

    always_comb begin
        case (acq_source_sel)
            2'b00:   selected_probe = probe_adc_sample;
            2'b01:   selected_probe = probe_dlo_sample;
            2'b10:   selected_probe = probe_dac_sample;
            default: selected_probe = probe_adc_sample;
        endcase
    end

    wire        acq_empty = (acq_wr_ptr == acq_rd_ptr);
    wire        acq_full  = (acq_wr_ptr[ACQ_PTR_W] != acq_rd_ptr[ACQ_PTR_W]) &&
                            (acq_wr_ptr[ACQ_PTR_W-1:0] == acq_rd_ptr[ACQ_PTR_W-1:0]);
    wire [31:0] acq_head  = acq_mem[acq_rd_ptr[ACQ_PTR_W-1:0]];

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n || clear_fifos) begin
            acq_wr_ptr <= '0;
            acq_rd_ptr <= '0;
        end else begin
            if (acq_arm && probe_valid && !acq_full) begin
                acq_mem[acq_wr_ptr[ACQ_PTR_W-1:0]] <= selected_probe;
                acq_wr_ptr <= acq_wr_ptr + 1'b1;
            end
            if (acq_pop && !acq_empty) begin
                acq_rd_ptr <= acq_rd_ptr + 1'b1;
            end
        end
    end

    // =========================================================================
    // Block 4: AXI4-Lite Read Handshake & Pop-on-Read
    // =========================================================================
    wire slv_reg_rden = s_axil_arready && s_axil_arvalid && !s_axil_rvalid;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            s_axil_arready <= 1'b0;
            s_axil_rvalid  <= 1'b0;
            s_axil_rresp   <= 2'b00;
            s_axil_rdata   <= '0;
            acc_pop        <= 1'b0;
            acq_pop        <= 1'b0;
        end else begin
            acc_pop <= 1'b0;
            acq_pop <= 1'b0;

            if (!s_axil_arready && s_axil_arvalid) begin
                s_axil_arready <= 1'b1;
            end else begin
                s_axil_arready <= 1'b0;
            end

            if (slv_reg_rden) begin
                s_axil_rvalid <= 1'b1;
                case (s_axil_araddr[7:2])
                    6'h01: s_axil_rdata <= {shots_completed, 10'd0, acq_full, acq_empty,
                                            acc_full, acc_empty, seq_done, seq_busy};
                    6'h02: s_axil_rdata <= {16'd0, cfg_num_shots};
                    6'h03: s_axil_rdata <= cfg_shot_period;
                    6'h04: s_axil_rdata <= {{(32-CMD_ADDR_WIDTH){1'b0}}, cfg_cmd_count};
                    6'h05: s_axil_rdata <= cfg_state_threshold;
                    6'h10: s_axil_rdata <= acc_head[63:32];
                    6'h11: begin
                        s_axil_rdata <= acc_head[31:0];
                        acc_pop      <= 1'b1;
                    end
                    6'h12: begin
                        s_axil_rdata <= acq_head;
                        acq_pop      <= 1'b1;
                    end
                    6'h13: s_axil_rdata <= cfg_fb_carrier_phase_inc;
                    6'h14: s_axil_rdata <= {16'd0, cfg_fb_pulse_length};
                    default: s_axil_rdata <= 32'hDEAD_BEEF;
                endcase
            end else if (s_axil_rvalid && s_axil_rready) begin
                s_axil_rvalid <= 1'b0;
            end
        end
    end

endmodule