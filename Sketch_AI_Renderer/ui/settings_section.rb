# frozen_string_literal: true

module SketchAI
  # ============================================================================
  # 设置面板 UI - 卡密管理与插件设置
  #
  # 功能：
  # - 卡密输入、验证、重置
  # - 插件偏好设置
  # - 输出目录设置
  # - 插件偏好设置
  # - 配置导入/导出
  # ============================================================================
  class SettingsPanel
    include UiHelper

    attr_reader :dialog, :config_store, :api_manager, :settings

    class << self
      attr_accessor :active_instance
    end

    DIALOG_WIDTH  = 420
    DIALOG_HEIGHT = 550
    DIALOG_TITLE  = '设置'

    def self.show(config_store:, api_manager:, settings:)
      panel = new(config_store: config_store, api_manager: api_manager, settings: settings)
      panel.show
      self.active_instance = panel
      panel
    end

    def initialize(config_store:, api_manager:, settings:)
      @config_store = config_store
      @api_manager = api_manager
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
          preferences_key: 'sketchai_settings_panel',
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
          'sketchai_settings_panel',
          DIALOG_WIDTH, DIALOG_HEIGHT,
          100, 100,
          true
        )
      end

      @dialog.set_html(generate_html)
    end

    def register_callbacks
      # 设置卡密
      @dialog.add_action_callback('set_api_key') do |_action_context, params|
        data = callback_params(params)
        key = data['key'].to_s
        result = @api_manager.set_api_key(key)
        @settings[:request_timeout] = @api_manager.timeout if result[:success]
        MainPanel.active_instance&.update_ui if result[:success] && defined?(MainPanel) && MainPanel.respond_to?(:active_instance)
        exec_js(result[:success] ? 'showSuccess' : 'showError', result[:message])
        update_ui
      end

      # 验证卡密
      @dialog.add_action_callback('verify_api_key') do |_action_context, params|
        key = callback_value(params, 'key').to_s
        exec_js('setVerifying', true)
        
        UI.start_timer(0.1, false) do
          result = @api_manager.verify_key(key)
          exec_js('setVerifying', false)
          
          if result[:success]
            exec_js('showSuccess', "#{result[:message]}，请点击“保存配置”")
          else
            exec_js('showError', result[:message])
          end
        end
      end

      # 重置卡密
      @dialog.add_action_callback('reset_api_key') do |_action_context, _params|
        @api_manager.reset_key
        MainPanel.active_instance&.update_ui if defined?(MainPanel) && MainPanel.respond_to?(:active_instance)
        update_ui
      end

      # 设置输出目录
      @dialog.add_action_callback('set_output_dir') do |_action_context, params|
        dir = callback_value(params, 'dir').to_s
        @settings[:output_directory] = dir
        exec_js('showSuccess', '输出目录已保存')
        update_ui
      end

      @dialog.add_action_callback('pick_output_dir') do |_action_context, _params|
        dir = if UI.respond_to?(:select_directory)
                UI.select_directory(title: '选择输出目录')
              end
        next unless dir

        @settings[:output_directory] = dir
        exec_js('showSuccess', '输出目录已保存')
        update_ui
      end

      @dialog.add_action_callback('toggle_option') do |_action_context, params|
        data = callback_params(params)
        option = data['option'].to_s
        value = !!data['value']
        return if option.empty?

        @settings[option.to_sym] = value
        update_ui
      end

      # 重置所有设置
      @dialog.add_action_callback('reset_all') do |_action_context, _params|
        @settings.reset_to_defaults
        @api_manager.set_timeout(@settings[:request_timeout])
        update_ui
        exec_js('showSuccess', '已重置为默认设置')
      end

      # 刷新
      @dialog.add_action_callback('refresh') do |_action_context, _params|
        update_ui
      end
    end

    def update_ui
      return unless @dialog

      state = {
        api_configured: @api_manager.configured?,
        api_key_preview: @api_manager.configured? ? @api_manager.config_summary[:key_preview] : '未设置',
        output_directory: @settings[:output_directory],
        default_resolution: @settings[:default_resolution],
        lock_aspect_ratio: @settings[:lock_aspect_ratio],
        auto_update_preview: @settings[:auto_update_preview]
      }

      exec_js('updateSettingsState', state)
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
            .container { max-width: 380px; margin: 0 auto; }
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
            .input-group { margin-bottom: 12px; }
            .input-label {
              font-size: 12px;
              color: #666;
              margin-bottom: 6px;
              display: block;
            }
            .text-input {
              width: 100%;
              padding: 10px 12px;
              border: 1px solid #d9d9d9;
              border-radius: 6px;
              font-size: 14px;
              transition: border-color 0.2s;
            }
            .text-input:focus {
              outline: none;
              border-color: #667eea;
              box-shadow: 0 0 0 2px rgba(102, 126, 234, 0.1);
            }
            .input-row {
              display: flex;
              gap: 8px;
            }
            .input-row .text-input { flex: 1; }
            .status-badge {
              display: inline-block;
              padding: 4px 10px;
              border-radius: 12px;
              font-size: 11px;
              font-weight: 500;
              margin-left: 8px;
            }
            .status-configured { background: #e6f7ed; color: #27ae60; }
            .status-not-configured { background: #fff2f0; color: #ff4d4f; }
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
            .btn-danger { background: #fff2f0; color: #ff4d4f; }
            .btn-danger:hover { background: #ffe5e5; }
            .btn-block { width: 100%; margin-top: 8px; }
            .btn-group { display: flex; gap: 8px; }
            .btn-group .btn { flex: 1; }
            .toast {
              position: fixed;
              top: 20px; left: 50%;
              transform: translateX(-50%);
              padding: 12px 20px;
              border-radius: 8px;
              font-size: 13px;
              z-index: 1001;
              display: none;
            }
            .toast.show { display: block; animation: slideDown 0.3s ease; }
            .toast-success { background: #f6ffed; border: 1px solid #b7eb8f; color: #52c41a; }
            .toast-error { background: #fff2f0; border: 1px solid #ffccc7; color: #ff4d4f; }
            @keyframes slideDown {
              from { opacity: 0; transform: translate(-50%, -20px); }
              to { opacity: 1; transform: translate(-50%, 0); }
            }
            .verifying { opacity: 0.6; pointer-events: none; }
          </style>
        </head>
        <body>
          <div class="container">
            <h2>设置</h2>

            <div class="card">
              <div class="card-title">
                卡密
                <span class="status-badge" id="apiStatus">未配置</span>
              </div>
              <div class="input-group">
                <label class="input-label">卡密</label>
                <div class="input-row">
                  <input type="password" class="text-input" id="apiKeyInput" placeholder="请输入购买获得的卡密">
                  <button class="btn btn-secondary" id="verifyBtn" onclick="verifyKey()">测试连接</button>
                </div>
                <div class="help-text">只需要填写卡密；真实渲染接口和密钥由官方代理保护，不会保存在插件里。</div>
              </div>
              <div class="btn-group">
                <button class="btn btn-secondary" onclick="saveKey()">保存配置</button>
                <button class="btn btn-danger" onclick="resetKey()">重置</button>
              </div>
            </div>

            <div class="card">
              <div class="card-title">插件设置</div>
              <div class="input-group">
                <label class="input-label">输出目录</label>
                <div class="input-row">
                  <input type="text" class="text-input" id="outputDirInput" placeholder="选择输出目录" onchange="saveOutputDir()">
                  <button class="btn btn-secondary" onclick="pickOutputDir()">浏览</button>
                </div>
              </div>
              <div class="option-row">
                <span class="option-label">锁定宽高比</span>
                <div class="toggle-switch" id="aspectLockToggle" onclick="toggleOption('lock_aspect_ratio')"></div>
              </div>
              <div class="option-row">
                <span class="option-label">自动更新预览</span>
                <div class="toggle-switch active" id="autoUpdateToggle" onclick="toggleOption('auto_update_preview')"></div>
              </div>
            </div>

            <button class="btn btn-danger btn-block" onclick="resetAll()">重置所有设置为默认值</button>
          </div>

          <div class="toast" id="toast"></div>

          <script>
            let currentState = {};

            function updateSettingsState(state) {
              currentState = state;
              
              // 更新卡密状态
              const statusBadge = document.getElementById('apiStatus');
              if (state.api_configured) {
                statusBadge.textContent = '已配置';
                statusBadge.className = 'status-badge status-configured';
                document.getElementById('apiKeyInput').value = '';
                document.getElementById('apiKeyInput').placeholder = state.api_key_preview + '（留空不修改）';
              } else {
                statusBadge.textContent = '未配置';
                statusBadge.className = 'status-badge status-not-configured';
                document.getElementById('apiKeyInput').value = '';
                document.getElementById('apiKeyInput').placeholder = '请输入购买获得的卡密';
              }
              
              document.getElementById('outputDirInput').value = state.output_directory || '';
              
                            document.getElementById('aspectLockToggle').classList.toggle('active', state.lock_aspect_ratio);
              document.getElementById('autoUpdateToggle').classList.toggle('active', state.auto_update_preview);
            }

            function verifyKey() {
              const key = document.getElementById('apiKeyInput').value.trim();
              if (!key && !currentState.api_configured) {
                showError('请输入购买获得的卡密');
                return;
              }
              setVerifying(true);
              sketchup.verify_api_key(JSON.stringify({ key: key }));
            }

            function setVerifying(verifying) {
              const btn = document.getElementById('verifyBtn');
              btn.disabled = verifying;
              btn.textContent = verifying ? '测试中...' : '测试连接';
              btn.classList.toggle('verifying', verifying);
            }

            function saveKey() {
              const key = document.getElementById('apiKeyInput').value.trim();
              if (!key && !currentState.api_configured) {
                showError('\u8bf7\u8f93\u5165\u8d2d\u4e70\u83b7\u5f97\u7684\u5361\u5bc6');
                return;
              }
              sketchup.set_api_key(JSON.stringify({ key: key }));
            }

            function resetKey() {
              sketchup.reset_api_key('');
              showSuccess('卡密已重置');
            }

            function saveOutputDir() {
              const dir = document.getElementById('outputDirInput').value;
              sketchup.set_output_dir(JSON.stringify({ dir: dir }));
            }

            function pickOutputDir() {
              sketchup.pick_output_dir('');
            }

            function toggleOption(option) {
              const toggle = document.getElementById(option === 'lock_aspect_ratio' ? 'aspectLockToggle' : 'autoUpdateToggle');
              toggle.classList.toggle('active');
              sketchup.toggle_option(JSON.stringify({ option: option, value: toggle.classList.contains('active') }));
            }

            function resetAll() {
              if (confirm('确定要重置所有设置为默认值吗？')) {
                sketchup.reset_all('');
              }
            }

            function showSuccess(message) {
              const toast = document.getElementById('toast');
              toast.textContent = message;
              toast.className = 'toast show toast-success';
              setTimeout(() => { toast.className = 'toast'; }, 3000);
            }

            function showError(message) {
              const toast = document.getElementById('toast');
              toast.textContent = message;
              toast.className = 'toast show toast-error';
              setTimeout(() => { toast.className = 'toast'; }, 3000);
            }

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
