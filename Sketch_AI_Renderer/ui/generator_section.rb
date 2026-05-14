# frozen_string_literal: true

module SketchAI
  # ============================================================================
  # 生成参数区域 UI - 提示词输入、参考图管理、生成控制
  #
  # 功能：
  # - 提示词输入与模板选择
  # - 历史提示词快速复用
  # - 参考图上传与管理（缩略图网格、权重滑块）
  # - 生成参数设置
  # - 生成进度显示
  # ============================================================================
  class GeneratorSection
    include UiHelper

    attr_reader :dialog, :prompt_manager, :reference_manager, :image_generator

    class << self
      attr_accessor :active_instance
    end

    DIALOG_WIDTH  = 450
    DIALOG_HEIGHT = 600
    DIALOG_TITLE  = '生成参数'

    def self.show(prompt_manager:, reference_manager:, image_generator:)
      section = new(
        prompt_manager: prompt_manager,
        reference_manager: reference_manager,
        image_generator: image_generator
      )
      section.show
      self.active_instance = section
      section
    end

    def initialize(prompt_manager:, reference_manager:, image_generator:)
      @prompt_manager = prompt_manager
      @reference_manager = reference_manager
      @image_generator = image_generator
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
          preferences_key: 'sketchai_generator_panel',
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
          'sketchai_generator_panel',
          DIALOG_WIDTH, DIALOG_HEIGHT,
          100, 100,
          true
        )
      end

      @dialog.set_html(generate_html)
    end

    def register_callbacks
      # 设置提示词
      @dialog.add_action_callback('set_prompt') do |_action_context, params|
        prompt = callback_value(params, 'prompt').to_s
        @prompt_manager.set_prompt(prompt)
        update_ui
      end

      # 应用模板
      @dialog.add_action_callback('apply_template') do |_action_context, params|
        name = callback_value(params, 'name').to_s
        content = @prompt_manager.apply_template(name)
        if content
          exec_js('setPromptText', content)
        end
        update_ui
      end

      # 使用历史提示词
      @dialog.add_action_callback('use_history') do |_action_context, params|
        index = callback_value(params, 'index').to_i
        @prompt_manager.use_history(index)
        update_ui
      end

      # 添加参考图
      @dialog.add_action_callback('pick_reference') do |_action_context, _params|
        file_path = if UI.respond_to?(:openpanel)
                      UI.openpanel('选择参考图', nil, 'Image Files|*.png;*.jpg;*.jpeg;*.webp;*.bmp||')
                    end
        next unless file_path && File.exist?(file_path)

        result = @reference_manager.add(file_path)
        update_ui
        exec_js(result[:success] ? 'showSuccess' : 'showError', result[:success] ? '参考图已添加' : result[:message])
      end

      # 添加参考图
      @dialog.add_action_callback('add_reference') do |_action_context, params|
        file_path = callback_value(params, 'path').to_s
        if File.exist?(file_path)
          result = @reference_manager.add(file_path)
          update_ui
          exec_js(result[:success] ? 'showSuccess' : 'showError', result[:success] ? '参考图已添加' : result[:message])
        end
      end

      # 移除参考图
      @dialog.add_action_callback('remove_reference') do |_action_context, params|
        image_id = callback_value(params, 'id').to_s
        @reference_manager.remove(image_id)
        update_ui
      end

      # 更新参考图权重
      @dialog.add_action_callback('update_weight') do |_action_context, params|
        data = callback_params(params)
        @reference_manager.update_weight(data['id'], data['weight'].to_f)
        update_ui
      end

      # 执行生成
      @dialog.add_action_callback('generate') do |_action_context, params|
        handle_generate(params)
      end

      # 刷新
      @dialog.add_action_callback('refresh') do |_action_context, _params|
        update_ui
      end
    end

    def handle_generate(params)
      data = callback_params(params)
      prompt = data['prompt']
      resolution = data['resolution'] || '1024x1024'

      @prompt_manager.set_prompt(prompt) if prompt && !prompt.strip.empty?
      exec_js('setGenerating', true)

      capture_module = @image_generator.capture_module
      screenshot_result = capture_module.capture
      unless screenshot_result[:success]
        exec_js('setGenerating', false)
        exec_js('showError', screenshot_result[:message])
        return
      end

      # Keep SketchUp responsive while the third-party API works.
      Thread.new do
        result = @image_generator.generate(
          prompt: prompt,
          resolution: resolution,
          screenshot: screenshot_result[:path]
        )

        UI.start_timer(0.1, false) do
          exec_js('setGenerating', false)
          if result[:success]
            exec_js('showSuccess', "生成完成，文件已保存: #{result[:path]}")
          else
            exec_js('showError', result[:message])
          end
          update_ui
        end
      rescue StandardError => e
        SketchAI.log("[GeneratorSection] generate failed: #{e.class}: #{e.message}") if defined?(SketchAI)
        UI.start_timer(0.1, false) do
          exec_js('setGenerating', false)
          exec_js('showError', '生成失败，请稍后重试或联系管理员。')
          update_ui
        end
      end
    end

    def update_ui
      return unless @dialog

      state = {
        current_prompt: @prompt_manager.current_prompt,
        templates: @prompt_manager.available_templates,
        history: @prompt_manager.recent_history,
        references: @reference_manager.to_ui_data,
        reference_count: @reference_manager.images.size,
        max_references: ReferenceImageManager::MAX_IMAGES,
        generating: @image_generator.generating?
      }

      exec_js('updateGeneratorState', state)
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
            .container { max-width: 410px; margin: 0 auto; }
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
              display: flex;
              align-items: center;
              justify-content: space-between;
            }
            .template-chips {
              display: flex;
              gap: 8px;
              flex-wrap: wrap;
              margin-bottom: 12px;
            }
            .chip {
              padding: 6px 14px;
              background: #f0f2f5;
              border: 1px solid #d9d9d9;
              border-radius: 20px;
              font-size: 12px;
              cursor: pointer;
              transition: all 0.2s;
            }
            .chip:hover { background: #e6f7ed; border-color: #667eea; }
            .chip.active { background: #667eea; color: white; border-color: #667eea; }
            .prompt-textarea {
              width: 100%;
              min-height: 100px;
              padding: 12px;
              border: 1px solid #d9d9d9;
              border-radius: 8px;
              font-size: 14px;
              resize: vertical;
              font-family: inherit;
              transition: border-color 0.2s;
            }
            .prompt-textarea:focus {
              outline: none;
              border-color: #667eea;
              box-shadow: 0 0 0 3px rgba(102, 126, 234, 0.1);
            }
            .history-list {
              max-height: 120px;
              overflow-y: auto;
              margin-top: 12px;
            }
            .history-item {
              padding: 8px 12px;
              background: #f8f9fa;
              border-radius: 6px;
              margin-bottom: 6px;
              font-size: 12px;
              cursor: pointer;
              transition: background 0.2s;
              white-space: nowrap;
              overflow: hidden;
              text-overflow: ellipsis;
            }
            .history-item:hover { background: #e6f7ed; }
            .reference-grid {
              display: grid;
              grid-template-columns: repeat(5, 1fr);
              gap: 8px;
              margin-bottom: 12px;
            }
            .ref-slot {
              aspect-ratio: 1;
              background: #f0f2f5;
              border: 2px dashed #d9d9d9;
              border-radius: 8px;
              display: flex;
              align-items: center;
              justify-content: center;
              cursor: pointer;
              transition: all 0.2s;
              position: relative;
            }
            .ref-slot:hover { border-color: #667eea; }
            .ref-slot.has-image { border-style: solid; border-color: #667eea; }
            .ref-slot img { width: 100%; height: 100%; object-fit: cover; border-radius: 6px; }
            .ref-slot .remove-btn {
              position: absolute;
              top: -6px;
              right: -6px;
              width: 20px;
              height: 20px;
              background: #ff4d4f;
              color: white;
              border-radius: 50%;
              display: none;
              align-items: center;
              justify-content: center;
              font-size: 12px;
              cursor: pointer;
            }
            .ref-slot.has-image:hover .remove-btn { display: flex; }
            .weight-slider {
              width: 100%;
              margin-top: 8px;
            }
            .weight-label {
              font-size: 11px;
              color: #666;
              display: flex;
              justify-content: space-between;
            }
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
            .btn-primary:hover:not(:disabled) { transform: translateY(-1px); box-shadow: 0 4px 12px rgba(102, 126, 234, 0.4); }
            .btn-primary:disabled { opacity: 0.5; cursor: not-allowed; }
            .btn-secondary { background: #f0f2f5; color: #333; }
            .btn-secondary:hover { background: #e4e6e9; }
            .btn-block { width: 100%; }
            .generating-overlay {
              position: fixed;
              top: 0; left: 0; right: 0; bottom: 0;
              background: rgba(0,0,0,0.5);
              display: none;
              align-items: center;
              justify-content: center;
              z-index: 1000;
            }
            .generating-overlay.active { display: flex; }
            .generating-box {
              background: white;
              padding: 30px 40px;
              border-radius: 12px;
              text-align: center;
            }
            .spinner {
              width: 40px; height: 40px;
              border: 4px solid #f0f2f5;
              border-top-color: #667eea;
              border-radius: 50%;
              animation: spin 0.8s linear infinite;
              margin: 0 auto 16px;
            }
            @keyframes spin { to { transform: rotate(360deg); } }
            .toast {
              position: fixed;
              top: 20px; left: 50%;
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
            <h2>生成参数</h2>

            <div class="card">
              <div class="card-title">提示词</div>
              <div class="template-chips" id="templateChips"></div>
              <textarea class="prompt-textarea" id="promptInput" placeholder="描述你想要的渲染效果..."></textarea>
              <div class="history-list" id="historyList"></div>
            </div>

            <div class="card">
              <div class="card-title">
                参考图
                <span id="refCount">0/5</span>
              </div>
              <div class="reference-grid" id="referenceGrid"></div>
              <button class="btn btn-secondary btn-block" onclick="addReference()">+ 添加参考图</button>
            </div>

            <button class="btn btn-primary btn-block" id="generateBtn" onclick="generate()">
              ✨ 生成效果图
            </button>
          </div>

          <div class="generating-overlay" id="generatingOverlay">
            <div class="generating-box">
              <div class="spinner"></div>
              <div>AI 正在生成中...</div>
            </div>
          </div>

          <div class="toast" id="toast"></div>

          <script>
            let currentState = {};

            function normalizeString(value) {
              return value === null || value === undefined ? '' : String(value);
            }

            function escapeHtml(value) {
              return normalizeString(value).replace(/[&<>"']/g, function(ch) {
                return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[ch];
              });
            }

            function escapeAttr(value) {
              return escapeHtml(value).replace(/`/g, '&#96;');
            }

            function fileUrl(path) {
              return path ? 'file:///' + normalizeString(path).replace(/\\/g, '/') : '';
            }

            function updateGeneratorState(state) {
              currentState = state;
              
              // 更新提示词
              document.getElementById('promptInput').value = state.current_prompt || '';
              
              // 更新模板
              const chipsContainer = document.getElementById('templateChips');
              chipsContainer.innerHTML = state.templates.map(t => 
                '<div class="chip" data-action="apply-template" data-template-name="' + escapeAttr(t.name) + '">' +
                  escapeHtml(t.name) +
                '</div>'
              ).join('');
              
              // 更新历史
              const historyContainer = document.getElementById('historyList');
              if (state.history && state.history.length > 0) {
                historyContainer.innerHTML = '<div style="font-size:12px;color:#666;margin-bottom:8px;">历史记录</div>' +
                  state.history.map((h, i) => 
                    '<div class="history-item" data-action="use-history" data-history-index="' + i + '">' +
                      escapeHtml(h) +
                    '</div>'
                  ).join('');
              } else {
                historyContainer.innerHTML = '';
              }
              
              // 更新参考图
              const grid = document.getElementById('referenceGrid');
              let slots = '';
              for (let i = 0; i < state.max_references; i++) {
                if (state.references && state.references[i]) {
                  const ref = state.references[i];
                  slots += '<div class="ref-slot has-image">' +
                    '<img src="' + fileUrl(ref.file_path) + '" alt="参考图">' +
                    '<div class="remove-btn" data-action="remove-reference" data-reference-id="' + escapeAttr(ref.id) + '">×</div>' +
                    '</div>';
                } else {
                  slots += '<div class="ref-slot" onclick="addReference()">+</div>';
                }
              }
              grid.innerHTML = slots;
              document.getElementById('refCount').textContent = state.reference_count + '/' + state.max_references;
              
              // 更新生成按钮
              const btn = document.getElementById('generateBtn');
              btn.disabled = state.generating;
              btn.textContent = state.generating ? '生成中...' : '✨ 生成效果图';
            }

            function setPromptText(text) {
              document.getElementById('promptInput').value = text;
              sketchup.set_prompt(JSON.stringify({ prompt: text }));
            }

            function applyTemplate(name) {
              sketchup.apply_template(JSON.stringify({ name: name }));
            }

            function useHistory(index) {
              sketchup.use_history(JSON.stringify({ index: index }));
            }

            function addReference() {
              sketchup.pick_reference('');
            }

            function removeReference(id) {
              sketchup.remove_reference(JSON.stringify({ id: id }));
            }

            function generate() {
              const prompt = document.getElementById('promptInput').value;
              sketchup.generate(JSON.stringify({ prompt: prompt }));
            }

            function setGenerating(isGenerating) {
              const overlay = document.getElementById('generatingOverlay');
              overlay.className = isGenerating ? 'generating-overlay active' : 'generating-overlay';
            }

            function showToast(message, isSuccess) {
              const toast = document.getElementById('toast');
              toast.textContent = normalizeMessage(message);
              toast.className = 'toast show ' + (isSuccess ? 'toast-success' : 'toast-error');
              setTimeout(() => { toast.className = 'toast'; }, 3000);
            }

            function normalizeMessage(message) {
              if (message === null || message === undefined) return '';
              if (typeof message === 'string') return message;
              try { return JSON.stringify(message); } catch (e) { return String(message); }
            }

            function showSuccess(message) { showToast(message, true); }
            function showError(message) { showToast(message, false); }

            function bindDynamicEvents() {
              if (window._sketchai_generator_events_bound) return;
              window._sketchai_generator_events_bound = true;

              document.addEventListener('click', function(event) {
                let target = event.target;
                let action = null;

                while (target && target !== document) {
                  if (target.getAttribute) {
                    action = target.getAttribute('data-action');
                    if (action) break;
                  }
                  target = target.parentNode;
                }

                if (!action || !target) return;

                if (action === 'apply-template') {
                  applyTemplate(target.getAttribute('data-template-name') || '');
                  return;
                }

                if (action === 'use-history') {
                  const index = parseInt(target.getAttribute('data-history-index') || '-1', 10);
                  if (index >= 0) useHistory(index);
                  return;
                }

                if (action === 'remove-reference') {
                  const id = target.getAttribute('data-reference-id') || '';
                  if (id) removeReference(id);
                }
              });
            }

            document.addEventListener('DOMContentLoaded', function() {
              bindDynamicEvents();
              sketchup.refresh('');
            });
          </script>
        </body>
        </html>
      HTML
    end
  end
end
