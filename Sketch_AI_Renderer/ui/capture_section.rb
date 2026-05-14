# frozen_string_literal: true

require 'fileutils'

module SketchAI
  # ============================================================================
  # 截图区域 UI - 视图捕获与预览控制
  #
  # 功能：
  # - 显示当前截图预览
  # - 分辨率设置（1K/2K/4K）
  # - 宽高比锁定选项
  # - 自动更新预览开关
  # - 手动保存截图
  # ============================================================================
  class CaptureSection
    include UiHelper

    attr_reader :dialog, :capture_module, :settings

    class << self
      attr_accessor :active_instance
    end

    DIALOG_WIDTH  = 400
    DIALOG_HEIGHT = 500
    DIALOG_TITLE  = '截图设置'

    def self.show(capture_module:, settings:)
      section = new(capture_module: capture_module, settings: settings)
      section.show
      self.active_instance = section
      section
    end

    def initialize(capture_module:, settings:)
      @capture_module = capture_module
      @settings = settings
      @dialog = nil
    end

    def show
      create_dialog
      bind_dialog_lifecycle(self.class)
      register_callbacks
      update_ui
      @dialog.show
    end

    def close
      @dialog.close if @dialog
    end

    private

    def create_dialog
      if html_dialog_available?
        @dialog = UI::HtmlDialog.new(
          dialog_title:  DIALOG_TITLE,
          preferences_key: 'sketchai_capture_panel',
          scrollable:    true,
          resizable:     true,
          width:         DIALOG_WIDTH,
          height:        DIALOG_HEIGHT,
          style:         UI::HtmlDialog::STYLE_DIALOG
        )
      else
        @dialog = UI::WebDialog.new(
          DIALOG_TITLE,
          true,
          'sketchai_capture_panel',
          DIALOG_WIDTH, DIALOG_HEIGHT,
          100, 100,
          true
        )
      end

      @dialog.set_html(generate_html)
    end

    def register_callbacks
      @dialog.add_action_callback('capture') do |_action_context, _params|
        result = @capture_module.capture
        update_ui
        if result[:success]
          exec_js('showPreview', result[:path], result[:width], result[:height])
        else
          exec_js('showError', result[:message])
        end
      end

      @dialog.add_action_callback('set_resolution') do |_action_context, params|
        res = callback_value(params, 'resolution').to_s
        @capture_module.set_resolution(res)
        update_ui
      end

      @dialog.add_action_callback('toggle_aspect_lock') do |_action_context, params|
        locked = callback_value(params, 'locked')
        locked = true if locked.nil?
        if locked
          @capture_module.lock_aspect_ratio('1:1')
        else
          @capture_module.unlock_aspect_ratio
        end
        update_ui
      end

      @dialog.add_action_callback('save_screenshot') do |_action_context, _params|
        last_path = @capture_module.last_capture_path
        unless last_path && File.exist?(last_path)
          exec_js('showError', '没有可保存的截图')
          next
        end

        save_path = if UI.respond_to?(:savepanel)
                      UI.savepanel('保存截图', File.dirname(last_path), File.basename(last_path))
                    end
        next unless save_path

        begin
          FileUtils.cp(last_path, save_path)
          exec_js('showSuccess', "截图已保存: #{save_path}")
        rescue StandardError => e
          exec_js('showError', "保存截图失败: #{e.message}")
        end
      end

      @dialog.add_action_callback('toggle_auto_update') do |_action_context, params|
        enabled = callback_value(params, 'enabled')
        enabled = true if enabled.nil?
        @settings[:auto_update_preview] = enabled
        update_ui
      end

      @dialog.add_action_callback('refresh') do |_action_context, _params|
        update_ui
      end
    end

    def update_ui
      return unless @dialog

      state = {
        last_capture: @capture_module.last_capture_path,
        current_resolution: "#{@capture_module.current_resolution[0]}x#{@capture_module.current_resolution[1]}",
        aspect_ratio_locked: @capture_module.aspect_ratio_locked,
        auto_update_preview: @settings[:auto_update_preview],
        available_resolutions: Capture::DEFAULT_RESOLUTIONS.keys
      }

      exec_js('updateCaptureState', state)
    end

    def generate_html
      <<~HTML
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
          <meta charset="UTF-8">
          <meta name="viewport" content="width=device-width, initial-scale=1.0">
          <style>
            * { margin: 0; padding: 0; box-sizing: border-box; }
            body {
              font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", "Microsoft YaHei", sans-serif;
              background: #f5f7fa;
              padding: 20px;
              color: #333;
            }
            .container { max-width: 360px; margin: 0 auto; }
            h2 { text-align: center; margin-bottom: 20px; color: #2c3e50; font-size: 18px; }
            .card {
              background: white;
              border-radius: 10px;
              padding: 16px;
              margin-bottom: 16px;
              box-shadow: 0 2px 10px rgba(0,0,0,0.06);
            }
            .card-title {
              font-size: 14px;
              font-weight: 600;
              color: #2c3e50;
              margin-bottom: 12px;
            }
            .preview-box {
              background: #f0f2f5;
              border-radius: 8px;
              min-height: 150px;
              display: flex;
              align-items: center;
              justify-content: center;
              margin-bottom: 12px;
              border: 2px dashed #d9d9d9;
              overflow: hidden;
            }
            .preview-box.has-image { border-style: solid; border-color: #667eea; }
            .preview-box img { width: 100%; height: auto; display: block; }
            .placeholder { text-align: center; color: #999; }
            .resolution-options { display: flex; gap: 8px; margin-bottom: 12px; }
            .resolution-btn {
              flex: 1;
              padding: 10px;
              background: #f0f2f5;
              border: 1px solid #d9d9d9;
              border-radius: 8px;
              font-size: 13px;
              cursor: pointer;
              text-align: center;
              transition: all 0.2s;
            }
            .resolution-btn:hover { border-color: #667eea; }
            .resolution-btn.active { background: #667eea; color: white; border-color: #667eea; }
            .option-row {
              display: flex;
              align-items: center;
              justify-content: space-between;
              padding: 10px 0;
              border-bottom: 1px solid #f0f2f5;
            }
            .option-row:last-child { border-bottom: none; }
            .option-label { font-size: 13px; color: #666; }
            .toggle-switch {
              position: relative;
              width: 44px;
              height: 24px;
              background: #d9d9d9;
              border-radius: 12px;
              cursor: pointer;
              transition: background 0.2s;
            }
            .toggle-switch.active { background: #667eea; }
            .toggle-switch::after {
              content: '';
              position: absolute;
              top: 2px;
              left: 2px;
              width: 20px;
              height: 20px;
              background: white;
              border-radius: 50%;
              transition: transform 0.2s;
            }
            .toggle-switch.active::after { transform: translateX(20px); }
            .btn {
              padding: 10px 16px;
              border: none;
              border-radius: 8px;
              font-size: 14px;
              font-weight: 500;
              cursor: pointer;
              transition: all 0.2s;
            }
            .btn-primary {
              background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
              color: white;
            }
            .btn-primary:hover { transform: translateY(-1px); box-shadow: 0 4px 12px rgba(102, 126, 234, 0.4); }
            .btn-secondary { background: #f0f2f5; color: #333; }
            .btn-secondary:hover { background: #e4e6e9; }
            .btn-block { width: 100%; margin-top: 8px; }
            .toast {
              position: fixed;
              top: 20px;
              left: 50%;
              transform: translateX(-50%);
              padding: 12px 20px;
              border-radius: 8px;
              font-size: 13px;
              z-index: 1001;
              display: none;
              max-width: 92vw;
              max-height: 180px;
              overflow: auto;
              white-space: pre-wrap;
              word-break: break-word;
            }
            .toast.show { display: block; animation: slideDown 0.3s ease; }
            .toast-success { background: #f6ffed; border: 1px solid #b7eb8f; color: #52c41a; }
            .toast-error { background: #fff2f0; border: 1px solid #ffccc7; color: #ff4d4f; }
            @keyframes slideDown {
              from { opacity: 0; transform: translate(-50%, -20px); }
              to { opacity: 1; transform: translate(-50%, 0); }
            }
          </style>
        </head>
        <body>
          <div class="container">
            <h2>截图设置</h2>

            <div class="card">
              <div class="card-title">预览</div>
              <div class="preview-box" id="previewBox">
                <div class="placeholder">暂无截图</div>
              </div>
              <button class="btn btn-primary btn-block" onclick="capture()">📷 捕获当前视图</button>
              <button class="btn btn-secondary btn-block" onclick="saveScreenshot()" id="saveBtn" disabled>💾 保存截图</button>
            </div>

            <div class="card">
              <div class="card-title">分辨率</div>
              <div class="resolution-options" id="resolutionOptions">
                <div class="resolution-btn active" data-res="1K">1K (1024×1024)</div>
                <div class="resolution-btn" data-res="2K">2K (2048×2048)</div>
                <div class="resolution-btn" data-res="4K">4K (4096×4096)</div>
              </div>
            </div>

            <div class="card">
              <div class="card-title">选项</div>
              <div class="option-row">
                <span class="option-label">锁定宽高比</span>
                <div class="toggle-switch active" id="aspectLockToggle" onclick="toggleAspectLock()"></div>
              </div>
              <div class="option-row">
                <span class="option-label">自动更新预览</span>
                <div class="toggle-switch" id="autoUpdateToggle" onclick="toggleAutoUpdate()"></div>
              </div>
            </div>
          </div>

          <div class="toast" id="toast"></div>

          <script>
            let currentState = {};

            function updateCaptureState(state) {
              currentState = state;
              
              const box = document.getElementById('previewBox');
              if (state.last_capture) {
                box.className = 'preview-box has-image';
                box.innerHTML = '<img src="file:///' + state.last_capture + '" alt="预览">';
                document.getElementById('saveBtn').disabled = false;
              } else {
                box.className = 'preview-box';
                box.innerHTML = '<div class="placeholder">暂无截图</div>';
                document.getElementById('saveBtn').disabled = true;
              }

              document.querySelectorAll('.resolution-btn').forEach(btn => {
                btn.classList.toggle('active', btn.dataset.res === state.current_resolution ||
                  state.current_resolution.includes(btn.dataset.res.replace('K', '')));
              });

              document.getElementById('aspectLockToggle').classList.toggle('active', !!state.aspect_ratio_locked);
              document.getElementById('autoUpdateToggle').classList.toggle('active', !!state.auto_update_preview);
            }

            function capture() {
              sketchup.capture('');
            }

            function showPreview(path, width, height) {
              const box = document.getElementById('previewBox');
              box.className = 'preview-box has-image';
              box.innerHTML = '<img src="file:///' + path + '" alt="预览">';
              document.getElementById('saveBtn').disabled = false;
            }

            function saveScreenshot() {
              sketchup.save_screenshot('');
            }

            function setResolution(res) {
              sketchup.set_resolution(JSON.stringify({ resolution: res }));
              document.querySelectorAll('.resolution-btn').forEach(btn => {
                btn.classList.toggle('active', btn.dataset.res === res);
              });
            }

            function toggleAspectLock() {
              const toggle = document.getElementById('aspectLockToggle');
              const locked = !toggle.classList.contains('active');
              sketchup.toggle_aspect_lock(JSON.stringify({ locked: locked }));
            }

            function toggleAutoUpdate() {
              const toggle = document.getElementById('autoUpdateToggle');
              const enabled = !toggle.classList.contains('active');
              sketchup.toggle_auto_update(JSON.stringify({ enabled: enabled }));
            }

            function normalizeMessage(message) {
              if (message === null || message === undefined) return '';
              if (typeof message === 'string') return message;
              try { return JSON.stringify(message); } catch (e) { return String(message); }
            }

            function showToast(message, isSuccess) {
              const toast = document.getElementById('toast');
              toast.textContent = normalizeMessage(message);
              toast.className = 'toast show ' + (isSuccess ? 'toast-success' : 'toast-error');
              setTimeout(() => { toast.className = 'toast'; }, 3000);
            }

            function showSuccess(message) { showToast(message, true); }
            function showError(message) { showToast(message, false); }

            document.querySelectorAll('.resolution-btn').forEach(btn => {
              btn.addEventListener('click', function() {
                setResolution(this.dataset.res);
              });
            });

            document.addEventListener('DOMContentLoaded', function() {
              sketchup.refresh('');
            });
          </script>
        </body>
        </html>
      HTML
    end
  end
end
