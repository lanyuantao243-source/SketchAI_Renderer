# frozen_string_literal: true

require 'thread'

module SketchAI
  # Main dark two-column panel inspired by modern AI image tools.
  class MainPanel
    include UiHelper

    DIALOG_WIDTH  = 1180
    DIALOG_HEIGHT = 760
    DIALOG_TITLE  = 'SketchAI Renderer'

    attr_reader :dialog, :config_store, :api_manager,
                :capture_module, :prompt_manager, :reference_manager,
                :history_manager, :image_generator, :settings

    class << self
      attr_accessor :active_instance
    end

    def self.show(config_store:, api_manager:, capture_module:,
                  prompt_manager:, reference_manager:, history_manager:,
                  image_generator:, settings:)
      panel = new(
        config_store: config_store,
        api_manager: api_manager,
        capture_module: capture_module,
        prompt_manager: prompt_manager,
        reference_manager: reference_manager,
        history_manager: history_manager,
        image_generator: image_generator,
        settings: settings
      )
      panel.show
      self.active_instance = panel
      panel
    end

    def initialize(config_store:, api_manager:, capture_module:,
                   prompt_manager:, reference_manager:, history_manager:,
                   image_generator:, settings:)
      @config_store = config_store
      @api_manager = api_manager
      @capture_module = capture_module
      @prompt_manager = prompt_manager
      @reference_manager = reference_manager
      @history_manager = history_manager
      @image_generator = image_generator
      @settings = settings
      @dialog = nil
      @input_image_path = nil
      @last_result_path = nil
      @generation_ui_seq = 0
      @ui_event_queue = Queue.new
      @ui_event_pump_started = false
    end

    def show
      create_dialog
      bind_dialog_lifecycle(self.class)
      register_callbacks
      @dialog.show
      start_ui_event_pump
      UI.start_timer(0.1, false) { inject_runtime_bootstrap }
      UI.start_timer(0.1, false) { update_ui } if defined?(UI)
    end

    def close
      @dialog.close if @dialog
    end

    def refresh
      update_ui
    end

    private

    def create_dialog
      if html_dialog_available?
        @dialog = UI::HtmlDialog.new(
          dialog_title: DIALOG_TITLE,
          preferences_key: 'sketchai_main_panel_dark',
          scrollable: false,
          resizable: true,
          width: DIALOG_WIDTH,
          height: DIALOG_HEIGHT,
          style: UI::HtmlDialog::STYLE_DIALOG
        )
      else
        @dialog = UI::WebDialog.new(DIALOG_TITLE, true, 'sketchai_main_panel_dark',
                                    DIALOG_WIDTH, DIALOG_HEIGHT, 100, 100, true)
      end
      @dialog.set_html(generate_html)
    end

    def register_callbacks
      @dialog.add_action_callback('main_dispatch') { |_ctx, params| handle_main_dispatch(params) }
      @dialog.add_action_callback('refresh') { |_ctx, _params| update_ui }
      @dialog.add_action_callback('client_log') do |_ctx, params|
        SketchAI.log("[MainPanel JS] #{callback_value(params)}") if defined?(SketchAI)
      end

      @dialog.add_action_callback('capture') { |_ctx, params| handle_capture(params) }

      @dialog.add_action_callback('upload_image') { |_ctx, _params| handle_upload_image }

      @dialog.add_action_callback('clear_input') { |_ctx, _params| handle_clear_input }

      @dialog.add_action_callback('add_reference') { |_ctx, _params| handle_add_reference }

      @dialog.add_action_callback('remove_reference') { |_ctx, params| handle_remove_reference(params) }

      @dialog.add_action_callback('generate') { |_ctx, params| handle_generate(params) }
      @dialog.add_action_callback('set_prompt') { |_ctx, params| handle_set_prompt(params) }
      @dialog.add_action_callback('delete_prompt_history') { |_ctx, params| handle_delete_prompt_history(params) }
      @dialog.add_action_callback('clear_prompt_history') { |_ctx, _params| handle_clear_prompt_history }
      @dialog.add_action_callback('cancel_generation') { |_ctx, _params| handle_cancel_generation }
      @dialog.add_action_callback('force_reset_generation') { |_ctx, _params| handle_force_reset_generation }
      @dialog.add_action_callback('open_settings') { |_ctx, _params| handle_open_settings }
      @dialog.add_action_callback('open_history') { |_ctx, _params| handle_open_history }
      @dialog.add_action_callback('open_file') { |_ctx, params| handle_open_file(params) }
    end

    def pick_image_file(title)
      return nil unless UI.respond_to?(:openpanel)

      UI.openpanel(title, nil, 'Image Files|*.png;*.jpg;*.jpeg;*.webp;*.bmp||')
    end

    def handle_main_dispatch(params)
      data = callback_params(params)
      action = data['action'].to_s
      payload = data['payload'] || {}
      SketchAI.log("[MainPanel] dispatch #{action}") if defined?(SketchAI)

      case action
      when 'capture' then handle_capture(payload)
      when 'upload_image' then handle_upload_image
      when 'clear_input' then handle_clear_input
      when 'add_reference' then handle_add_reference
      when 'remove_reference' then handle_remove_reference(payload)
      when 'generate' then handle_generate(payload)
      when 'set_prompt' then handle_set_prompt(payload)
      when 'delete_prompt_history' then handle_delete_prompt_history(payload)
      when 'clear_prompt_history' then handle_clear_prompt_history
      when 'cancel_generation' then handle_cancel_generation
      when 'force_reset_generation' then handle_force_reset_generation
      when 'open_settings' then handle_open_settings
      when 'open_history' then handle_open_history
      when 'open_file' then handle_open_file(payload)
      else
        exec_js('showToast', "未知按钮动作: #{action}", false)
      end
    rescue StandardError => e
      SketchAI.log("[MainPanel] dispatch failed #{action}: #{e.class} #{e.message}") if defined?(SketchAI)
      exec_js('showToast', "按钮动作失败: #{e.message}", false)
      update_ui
    end

    def handle_capture(params)
      data = callback_params(params)
      ratio = data['aspect_ratio'] || @settings[:capture_aspect_ratio] || @settings[:aspect_ratio] || '1:1'
      @settings[:capture_aspect_ratio] = ratio
      result = @capture_module.capture(aspect_ratio: ratio)
      if result[:success]
        @input_image_path = result[:path]
        exec_js('showToast', '已截取当前 SketchUp 视图', true)
      else
        exec_js('showToast', result[:message], false)
      end
      update_ui
    end

    def handle_upload_image
      path = pick_image_file('选择输入图片')
      if path && File.exist?(path)
        @input_image_path = path
        exec_js('showToast', '本地图片已加载', true)
      end
      update_ui
    end

    def handle_clear_input
      @input_image_path = nil
      update_ui
    end

    def handle_add_reference
      path = pick_image_file('选择参考图')
      if path && File.exist?(path)
        result = @reference_manager.add(path)
        exec_js('showToast', result[:success] ? '参考图已添加' : result[:message], result[:success])
      end
      update_ui
    end

    def handle_remove_reference(params)
      id = callback_value(params, 'id').to_s
      @reference_manager.remove(id)
      update_ui
    end

    def handle_cancel_generation
      result = @image_generator.cancel_current_generation!
      exec_js('showToast', result[:message], result[:success])
      update_ui
    end

    def handle_force_reset_generation
      @generation_ui_seq += 1
      result = @image_generator.force_reset_generation!
      exec_js('showToast', result[:message], result[:success])
      update_ui
    end

    def handle_open_settings
      SettingsPanel.show(config_store: @config_store, api_manager: @api_manager, settings: @settings)
    end

    def handle_open_history
      HistorySection.show(history_manager: @history_manager, image_generator: @image_generator)
    end

    def handle_open_file(params)
      path = callback_value(params, 'path').to_s
      return open_url(path) if remote_url?(path)
      return unless path && File.exist?(path)

      folder = File.directory?(path) ? path : File.dirname(path)
      open_local_file(folder)
    end

    def remote_url?(value)
      value.to_s.start_with?('http://', 'https://', 'data:image/')
    end

    def usable_result_path?(value)
      remote_url?(value) || (value && File.exist?(value))
    end

    def handle_generate(params)
      data = callback_params(params)
      prompt = data['prompt'].to_s.strip
      resolution = data['resolution'] || @settings[:default_resolution] || '1024x1024'
      aspect_ratio = data['aspect_ratio'] || @settings[:aspect_ratio] || '1:1'
      control_weight = sanitize_control_weight(data['control_weight'] || @settings[:control_weight] || 0.9)
      @settings[:default_resolution] = resolution
      @settings[:aspect_ratio] = aspect_ratio
      @settings[:control_weight] = control_weight

      if prompt.empty?
        exec_js('showToast', "\u8bf7\u8f93\u5165\u6548\u679c\u56fe\u63cf\u8ff0", false)
        return
      end

      unless @api_manager.configured?
        exec_js('showToast', "\u8bf7\u5148\u5728\u8bbe\u7f6e\u91cc\u586b\u5199\u5e76\u4fdd\u5b58\u5361\u5bc6", false)
        return
      end

      exec_js('setGeneratingState', true)
      exec_js('showToast', '已收到生成请求，正在准备截图和 API 调用...', true)
      @prompt_manager.set_prompt(prompt)
      SketchAI.log("[MainPanel] generate prompt=#{prompt[0, 80].inspect}") if defined?(SketchAI)
      @generation_ui_seq += 1
      ui_seq = @generation_ui_seq

      screenshot_path = @input_image_path
      unless screenshot_path && File.exist?(screenshot_path)
        exec_js('showToast', '正在截取当前 SketchUp 视图...', true)
        capture_result = @capture_module.capture(aspect_ratio: aspect_ratio)
        unless capture_result[:success]
          finalize_generation_ui(message: capture_result[:message], success: false)
          return
        end
        screenshot_path = capture_result[:path]
        @input_image_path = screenshot_path
        update_ui
      end

      Thread.new do
        enqueue_ui do
          next unless active_generation_ui?(ui_seq)
          exec_js('showToast', '后台生成线程已启动，正在进入 AI 请求流程...', true)
        end
        result = @image_generator.generate(prompt: prompt, resolution: resolution, aspect_ratio: aspect_ratio,
                                           screenshot: screenshot_path, control_weight: control_weight) do |_snapshot|
          enqueue_ui do
            next unless active_generation_ui?(ui_seq)

            update_ui
          end
        end
        enqueue_ui do
          next unless active_generation_ui?(ui_seq)

          if result[:success]
            @last_result_path = result[:path]
            message = if result[:remote_url]
                        '生成完成，但本地下载失败，已保留远程图片链接'
                      else
                        "\u751f\u6210\u5b8c\u6210\uff0c\u5df2\u4fdd\u5b58\u5230\u672c\u5730"
                      end
            finalize_generation_ui(result_path: @last_result_path, message: message, success: true)
          else
            finalize_generation_ui(message: result[:message], success: false)
          end
          update_ui
        end
      rescue StandardError => e
        enqueue_ui do
          next unless active_generation_ui?(ui_seq)

          finalize_generation_ui(message: "\u751f\u6210\u5f02\u5e38: #{e.message}", success: false)
          update_ui
        end
      end
    end

    def handle_set_prompt(params)
      data = callback_params(params)
      prompt = data['prompt'].to_s
      @prompt_manager.set_prompt(prompt)
      { success: true }
    end

    def handle_delete_prompt_history(params)
      data = callback_params(params)
      prompt = data['prompt'].to_s
      deleted = @prompt_manager.delete_history(prompt)
      exec_js('showToast', deleted ? "\u5df2\u5220\u9664\u8fd9\u6761\u63d0\u793a\u8bcd\u5386\u53f2" : "\u672a\u627e\u5230\u8fd9\u6761\u63d0\u793a\u8bcd\u5386\u53f2", deleted)
      update_ui
    end

    def handle_clear_prompt_history
      @prompt_manager.clear_history
      exec_js('showToast', "\u5df2\u6e05\u7a7a\u63d0\u793a\u8bcd\u5386\u53f2", true)
      update_ui
    end

    def finalize_generation_ui(result_path: nil, message:, success:)
      exec_js('finalizeGeneration', result_path, message, success)
      exec_js('forceUnlockGenerationUi')
    end

    def sanitize_control_weight(value)
      number = value.to_f
      number = 0.9 if value.nil? || value.to_s.strip.empty?
      [[number, 0.0].max, 1.0].min
    end

    def enqueue_ui(&block)
      @ui_event_queue << block if block
    rescue StandardError => e
      SketchAI.log("[MainPanel] enqueue ui failed: #{e.message}") if defined?(SketchAI)
    end

    def start_ui_event_pump
      return if @ui_event_pump_started || !defined?(UI)

      @ui_event_pump_started = true
      UI.start_timer(0.1, true) do
        drain_ui_events
        !!@dialog
      end
    rescue StandardError => e
      @ui_event_pump_started = false
      SketchAI.log("[MainPanel] ui event pump failed: #{e.message}") if defined?(SketchAI)
    end

    def drain_ui_events
      20.times do
        break if @ui_event_queue.empty?

        event = @ui_event_queue.pop(true)
        event.call
      rescue ThreadError
        break
      rescue StandardError => e
        SketchAI.log("[MainPanel] ui event failed: #{e.message}") if defined?(SketchAI)
      end
    end

    def active_generation_ui?(ui_seq)
      ui_seq == @generation_ui_seq
    end

    def update_ui
      return unless @dialog

      history_records = @history_manager.all
      latest = history_records.find { |record| record.status == 'success' && usable_result_path?(record.output_path) }
      @last_result_path ||= latest&.output_path if latest&.status == 'success'

      state = {
        api_configured: @api_manager.configured?,
        can_generate: @api_manager.configured?,
        generating: @image_generator.generating?,
        current_prompt: @prompt_manager.current_prompt,
        prompt_history: @prompt_manager.recent_history,
        input_image: @input_image_path,
        references: @reference_manager.to_ui_data,
        reference_count: @reference_manager.images.size,
        max_references: ReferenceImageManager::MAX_IMAGES,
        last_result: @last_result_path,
        history: history_records.map(&:to_h),
        history_count: history_records.size,
        history_dir: @history_manager.history_dir,
        output_dir: @image_generator.output_dir,
        resolution: @settings[:default_resolution],
        aspect_ratio: @settings[:aspect_ratio],
        capture_aspect_ratio: @settings[:capture_aspect_ratio] || @settings[:aspect_ratio] || '1:1',
        control_weight: @settings[:control_weight] || 0.9,
        generation: @image_generator.generation_state
      }

      exec_js('updateMainState', state)
    end

    def inject_runtime_bootstrap
      return unless @dialog

      @dialog.execute_script(main_panel_script)
    rescue StandardError => e
      SketchAI.log("[MainPanel] bootstrap inject failed: #{e.message}") if defined?(SketchAI)
    end

    def main_panel_script
      <<~'JS'
        (function() {
          if (window._sketchai_main_panel_script_loaded) {
            if (typeof bootMainPanel === 'function' && !window._sketchai_main_panel_ready) {
              bootMainPanel();
            }
            return;
          }
          window._sketchai_main_panel_script_loaded = true;

          var state = {};
          var currentResult = null;
          var watchdogTimer = null;
          var viewerScale = 1;
          var imageHistoryPage = 0;
          var promptHistoryPage = 0;
          var STUCK_THRESHOLD_MS = 180000;
          var SLOW_SERVICE_STUCK_THRESHOLD_MS = 1140000;

          function callRuby(action, payload) {
            var arg = (payload === undefined || payload === null) ? '' : payload;
            var bridge = window.sketchup;
            try {
              if (bridge && typeof bridge[action] === 'function') {
                return bridge[action](arg);
              }
            } catch (e) {
              showToast('按钮回调异常: ' + action + ' - ' + (e && e.message ? e.message : e), false);
              logClientError('callRuby.' + action, e);
              return false;
            }
            try {
              window.location = 'skp:' + action + '@' + encodeURIComponent(String(arg));
              return true;
            } catch (e) {
              showToast('按钮回调失败: ' + action, false);
              return false;
            }
          }

          function dispatch(action, payload) {
            return callRuby('main_dispatch', JSON.stringify({ action: action, payload: payload || {} }));
          }

          function syncPromptDraft() {
            var input = document.getElementById('promptInput');
            if (!input) return;
            dispatch('set_prompt', { prompt: input.value || '' });
          }

          function normalizeMessage(value) {
            if (value === null || value === undefined) return '';
            if (typeof value === 'string') return value;
            try { return JSON.stringify(value); } catch (e) { return String(value); }
          }

          function escapeHtml(value) {
            return normalizeMessage(value).replace(/[&<>"']/g, function(ch) {
              return {'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[ch];
            });
          }

          function fileUrl(path) {
            return path ? 'file:///' + String(path).replace(/\\/g, '/') : '';
          }

          function cacheBustedFileUrl(path) {
            var url = fileUrl(path);
            return url ? url + '?t=' + Date.now() : '';
          }

          function resultUrl(path) {
            if (!path) return '';
            var text = String(path);
            if (/^https?:\/\//i.test(text) || text.indexOf('data:image/') === 0) return text;
            return fileUrl(text);
          }

          function storageGet(key) {
            try { return window.localStorage ? window.localStorage.getItem(key) : null; } catch (e) { return null; }
          }

          function storageSet(key, value) {
            try { if (window.localStorage) window.localStorage.setItem(key, value); } catch (e) {}
          }

          function selectedResolution() {
            var el = document.getElementById('resolutionSelect');
            return (el && el.value) || storageGet('sketchai_resolution') || state.resolution || '1024x1024';
          }

          function selectedAspectRatio() {
            var active = document.querySelector('.ratio-btn.active');
            return (active && active.getAttribute('data-ratio')) || storageGet('sketchai_aspect_ratio') || state.aspect_ratio || '1:1';
          }

          function selectedControlWeight() {
            var el = document.getElementById('controlWeightRange');
            var raw = (el && el.value) || storageGet('sketchai_control_weight') || state.control_weight || '0.9';
            var value = parseFloat(raw);
            if (isNaN(value)) value = 0.9;
            return Math.max(0, Math.min(1, value));
          }

          function setControlWeight(value) {
            var weight = parseFloat(value);
            if (isNaN(weight)) weight = 0.9;
            weight = Math.max(0, Math.min(1, weight));
            var el = document.getElementById('controlWeightRange');
            var label = document.getElementById('controlWeightValue');
            if (el) el.value = weight.toFixed(2);
            if (label) label.textContent = weight.toFixed(2);
            storageSet('sketchai_control_weight', weight.toFixed(2));
          }

          function selectedCaptureAspectRatio() {
            var active = document.querySelector('.capture-ratio-btn.active');
            return (active && active.getAttribute('data-ratio')) || storageGet('sketchai_capture_aspect_ratio') || state.capture_aspect_ratio || selectedAspectRatio();
          }

          function setAspectRatio(value) {
            var ratio = value || '1:1';
            var buttons = document.querySelectorAll('.ratio-btn');
            var i;
            for (i = 0; i < buttons.length; i++) {
              buttons[i].classList.toggle('active', buttons[i].getAttribute('data-ratio') === ratio);
            }
            storageSet('sketchai_aspect_ratio', ratio);
          }

          function setCaptureAspectRatio(value) {
            var ratio = value || selectedAspectRatio();
            var buttons = document.querySelectorAll('.capture-ratio-btn');
            var i;
            for (i = 0; i < buttons.length; i++) {
              buttons[i].classList.toggle('active', buttons[i].getAttribute('data-ratio') === ratio);
            }
            storageSet('sketchai_capture_aspect_ratio', ratio);
          }

          function parseTime(value) {
            if (!value) return null;
            var time = Date.parse(value);
            return isNaN(time) ? null : time;
          }

          function generationState() {
            if (!state.generation) state.generation = {};
            return state.generation;
          }

          function generationElapsedSeconds(g) {
            var startedAt = parseTime(g.started_at);
            if (startedAt) {
              return Math.max(0, Math.floor((Date.now() - startedAt) / 1000));
            }
            return g.elapsed_seconds || 0;
          }

          function generationStuck(g) {
            if (!g.generating) return false;
            var lastProgress = parseTime(g.last_progress_at) || parseTime(g.started_at);
            if (!lastProgress) return false;
            if (g.stage === 'requesting' || g.stage === 'downloading') {
              return Date.now() - lastProgress >= SLOW_SERVICE_STUCK_THRESHOLD_MS;
            }
            return Date.now() - lastProgress >= STUCK_THRESHOLD_MS;
          }

          function formatDuration(totalSeconds) {
            var seconds = Math.max(0, parseInt(totalSeconds || 0, 10));
            var mins = Math.floor(seconds / 60);
            var secs = seconds % 60;
            return mins + '分 ' + secs + '秒';
          }

          function buildHistoryItems() {
            var source = state.history || [];
            var items = [];
            var i;
            for (i = 0; i < source.length; i++) {
              if (source[i] && source[i].status === 'success' && source[i].output_path) items.push(source[i]);
            }
            return items;
          }

          function buildPromptHistoryItems() {
            var source = (state.prompt_history && state.prompt_history.length) ? state.prompt_history : [];
            var fallback = state.history || [];
            var seen = {};
            var items = [];
            var prompt;
            var key;
            var i;

            if (source.length) {
              for (i = 0; i < source.length; i++) {
                prompt = normalizeMessage(source[i]).trim();
                key = normalizePromptKey(prompt);
                if (prompt && key && !seen[key]) {
                  seen[key] = true;
                  items.push({ prompt: prompt, resolution: '' });
                }
              }
              return items;
            }

            for (i = 0; i < fallback.length; i++) {
              prompt = normalizeMessage(fallback[i] && fallback[i].prompt).trim();
              key = normalizePromptKey(prompt);
              if (prompt && key && !seen[key]) {
                seen[key] = true;
                items.push({ prompt: prompt, status: fallback[i].status || '', resolution: fallback[i].resolution || '' });
              }
            }
            return items;
          }

          function normalizePromptKey(prompt) {
            var text = normalizeMessage(prompt).toLowerCase();
            var tokens = text
              .replace(/[\u3000\u3001\u3002\uff01\uff0c\uff1a\uff1b\uff1f\u2018\u2019\u201c\u201d\uff08\uff09\u3010\u3011\u300a\u300b,.!?;:"'()\[\]{}<>\r\n\t]+/g, ' ')
              .split(/\s+/)
              .filter(function(token) { return !!token; });
            var collapsed = [];
            var i;
            for (i = 0; i < tokens.length; i++) {
              if (collapsed[collapsed.length - 1] !== tokens[i]) collapsed.push(tokens[i]);
            }
            return collapsed.join('').replace(/\s+/g, '');
          }

          function renderInput() {
            var el = document.getElementById('inputThumb');
            var preview = document.getElementById('inputPreviewPanel');
            if (el) el.innerHTML = '<div class="empty">SU截图显示在右侧</div>';
            if (!preview) return;
            if (state.input_image) {
              preview.innerHTML = '<img class="input-preview-img" src="' + cacheBustedFileUrl(state.input_image) + '">';
            } else {
              preview.innerHTML = '<div class="empty"><div class="ico">SU</div><div>等待 SU 截图</div><div class="muted">点击左侧 SU截图 后显示在这里</div></div>';
            }
          }
          function renderRefs() {
            var grid = document.getElementById('refGrid');
            var refs = state.references || [];
            var html = '';
            var i;
            var ref;

            for (i = 0; i < (state.max_references || 5); i++) {
              ref = refs[i];
              html += ref ?
                '<div class="ref"><img src="' + fileUrl(ref.file_path) + '">' +
                  '<button class="close" type="button" data-action="remove-ref" data-index="' + i + '">x</button>' +
                '</div>' :
                '<div class="ref" data-action="add-ref">+</div>';
            }

            grid.innerHTML = html;
            document.getElementById('refCount').textContent = refs.length + '/' + (state.max_references || 5);
          }

          function renderHistoryRail(gridId, items, page, pageSize, emptyText, itemRenderer) {
            var grid = document.getElementById(gridId);
            var start = page * pageSize;
            var visible = items.slice(start, start + pageSize);
            var html = [];
            var i;

            if (!items.length) {
              grid.innerHTML = '<div class="muted">' + emptyText + '</div>';
              return;
            }

            for (i = 0; i < visible.length; i++) {
              html.push(itemRenderer(visible[i], start + i));
            }

            grid.innerHTML = html.join('');
          }

          function updateHistoryNav(prefix, page, items, pageSize) {
            var prev = document.getElementById(prefix + 'Prev');
            var next = document.getElementById(prefix + 'Next');
            var pageEl = document.getElementById(prefix + 'Page');
            var pages = Math.max(1, Math.ceil(items.length / pageSize));

            if (page >= pages) page = pages - 1;
            if (prev) prev.disabled = page <= 0;
            if (next) next.disabled = page >= pages - 1;
            if (pageEl) pageEl.textContent = items.length ? (page + 1) + '/' + pages : '0/0';
            return page;
          }

          function renderHistory() {
            var items = buildHistoryItems();
            var prompts = buildPromptHistoryItems();
            var imagePageSize = 5;
            var promptPageSize = 4;

            imageHistoryPage = updateHistoryNav('imageHistory', imageHistoryPage, items, imagePageSize);
            promptHistoryPage = updateHistoryNav('promptHistory', promptHistoryPage, prompts, promptPageSize);

            renderHistoryRail('imageHistoryGrid', items, imageHistoryPage, imagePageSize,
              '暂无可显示的成功图片（历史总数 ' + (state.history_count || 0) + '）',
              function(item, index) {
                return (
                  '<div class="hist" data-action="show-history" data-index="' + index + '">' +
                    '<img src="' + fileUrl(item.output_path) + '">' +
                    '<div class="txt">' + escapeHtml(item.prompt || '') + '</div>' +
                  '</div>'
                );
              }
            );

            renderHistoryRail('promptHistoryGrid', prompts, promptHistoryPage, promptPageSize,
              '暂无提示词历史',
              function(item, index) {
                return (
                '<div class="prompt-card" data-action="use-prompt-history" data-index="' + index + '">' +
                  '<button class="prompt-delete" type="button" title="\u5220\u9664\u8fd9\u6761" data-action="delete-prompt-history" data-index="' + index + '">x</button>' +
                  '<div class="prompt-card-text">' + escapeHtml(item.prompt) + '</div>' +
                  '<div class="prompt-card-meta">' + escapeHtml(item.resolution || '\u70b9\u51fb\u4f7f\u7528') + '</div>' +
                '</div>'
                );
              }
            );
          }

          function showHistoryResult(index) {
            var items = buildHistoryItems();
            if (items[index]) showResultImage(items[index].output_path);
          }

          function usePromptHistory(index) {
            var items = buildPromptHistoryItems();
            var promptInput = document.getElementById('promptInput');
            if (items[index] && promptInput) {
              promptInput.value = items[index].prompt;
              updatePromptCount();
              syncPromptDraft();
            }
          }

          function deletePromptHistory(index) {
            var items = buildPromptHistoryItems();
            if (!items[index]) return;
            dispatch('delete_prompt_history', { prompt: items[index].prompt });
          }

          function clearPromptHistory() {
            if (!buildPromptHistoryItems().length) {
              showToast('\u6682\u65e0\u53ef\u6e05\u7a7a\u7684\u63d0\u793a\u8bcd\u5386\u53f2', false);
              return;
            }
            if (window.confirm && !window.confirm('\u786e\u5b9a\u6e05\u7a7a\u5168\u90e8\u63d0\u793a\u8bcd\u5386\u53f2\u5417\uff1f')) return;
            dispatch('clear_prompt_history');
          }

          function showResultImage(path) {
            if (!path) return;
            currentResult = path;
            document.getElementById('resultPanel').innerHTML = '<img class="result-img clickable-img" data-action="preview-result" src="' + resultUrl(path) + '" title="点击放大查看">';
          }

          function openImageViewer(path) {
            var viewer = document.getElementById('imageViewer');
            var image = document.getElementById('imageViewerImg');
            if (!viewer || !image || !path) return;
            viewerScale = 1;
            image.src = resultUrl(path);
            image.style.transform = 'scale(1)';
            viewer.className = 'image-viewer show';
          }

          function closeImageViewer() {
            var viewer = document.getElementById('imageViewer');
            var image = document.getElementById('imageViewerImg');
            if (viewer) viewer.className = 'image-viewer';
            if (image) image.src = '';
          }

          function zoomImageViewer(delta) {
            var image = document.getElementById('imageViewerImg');
            if (!image || !image.src) return;
            viewerScale = Math.max(0.25, Math.min(6, viewerScale + delta));
            image.style.transform = 'scale(' + viewerScale + ')';
          }

          function updateStatusText() {
            var g = generationState();
            var summary;

            if (g.generating) {
              summary = (g.message || '正在生成中') + ' | 已耗时 ' + formatDuration(generationElapsedSeconds(g));
              if (g.cancel_requested) summary += ' | 正在取消';
              if (generationStuck(g)) summary += ' | 疑似卡住';
            } else {
              summary = state.api_configured ? '卡密已保存' : '请先填写并保存卡密';
            }

            document.getElementById('statusText').textContent = summary;
          }

          function renderGenerationOverlay() {
            var overlay = document.getElementById('overlay');
            var cancelBtn = document.getElementById('cancelGenBtn');
            var forceBtn = document.getElementById('forceResetBtn');
            var statusEl = document.getElementById('overlayStatus');
            var detailEl = document.getElementById('overlayDetail');
            var warningEl = document.getElementById('overlayWarning');
            var logEl = document.getElementById('overlayLog');
            var g = generationState();
            var logs = g.status_log || [];
            var html = [];
            var i;
            var active = !!g.generating && g.stage !== 'idle' && g.stage !== 'completed' && g.stage !== 'cancelled' && g.stage !== 'error';

            overlay.className = active ? 'overlay show' : 'overlay';
            document.getElementById('generateBtn').disabled = active;
            cancelBtn.disabled = !active || !!g.cancel_requested;
            forceBtn.disabled = !active && g.stage !== 'cancelling';

            statusEl.textContent = g.message || (g.generating ? '正在生成中...' : '等待开始');
            detailEl.textContent = g.generating ?
              ('阶段: ' + (g.stage || '-') + ' | 已耗时 ' + formatDuration(generationElapsedSeconds(g))) :
              '任务未执行时不会显示生成遮罩。';

            if (generationStuck(g)) {
              warningEl.className = 'watchdog show';
              if (g.stage === 'requesting' || g.stage === 'downloading') {
                warningEl.textContent = 'AI 服务响应时间异常偏长。4K 可能需要 10-18 分钟，若超过 18 分钟仍无结果再取消生成。';
              } else {
                warningEl.textContent = '已超过 3 分钟未收到新进度。建议先点“取消生成”，无响应再点“强制恢复”。';
              }
            } else {
              warningEl.className = 'watchdog';
              warningEl.textContent = '';
            }

            if (!logs.length) {
              logEl.innerHTML = '<div class="log-empty">等待生成日志...</div>';
              return;
            }

            for (i = 0; i < logs.length; i++) {
              html.push(
                '<div class="log-item ' + escapeHtml(logs[i].level || 'info') + '">' +
                  '<span class="log-time">' + escapeHtml(logs[i].time || '') + '</span>' +
                  '<span class="log-msg">' + escapeHtml(logs[i].message || '') + '</span>' +
                '</div>'
              );
            }
            logEl.innerHTML = html.join('');
            logEl.scrollTop = logEl.scrollHeight;
          }

          function updateMainState(nextState) {
            var promptInput;
            var resolutionSelect;
            var savedResolution;
            var g;

            window._sketchai_state_loaded = true;
            state = nextState || {};
            currentResult = state.last_result;
            g = generationState();

            try { renderInput(); } catch (e) { logClientError('renderInput', e); }
            try { renderRefs(); } catch (e) { logClientError('renderRefs', e); }
            try { renderHistory(); } catch (e) { logClientError('renderHistory', e); }
            try { renderGenerationOverlay(); } catch (e) { logClientError('renderGenerationOverlay', e); }
            if (!g.generating) forceUnlockGenerationUi();
            try { updateStatusText(); } catch (e) { logClientError('updateStatusText', e); }

            if (state.last_result) {
              showResultImage(state.last_result);
            } else {
              var historyItems = buildHistoryItems();
              if (historyItems.length) showResultImage(historyItems[0].output_path);
            }

            promptInput = document.getElementById('promptInput');
            if (!promptInput.value && state.current_prompt) promptInput.value = state.current_prompt;

            resolutionSelect = document.getElementById('resolutionSelect');
            savedResolution = storageGet('sketchai_resolution') || state.resolution;
            if (savedResolution) resolutionSelect.value = savedResolution;
            setAspectRatio(storageGet('sketchai_aspect_ratio') || state.aspect_ratio || '1:1');
            setCaptureAspectRatio(storageGet('sketchai_capture_aspect_ratio') || state.capture_aspect_ratio || selectedAspectRatio());
            setControlWeight(storageGet('sketchai_control_weight') || state.control_weight || 0.9);

            updatePromptCount();
          }

          function setGeneratingState(isGenerating) {
            var g = generationState();
            g.generating = !!isGenerating;
            if (isGenerating) {
              g.stage = 'starting';
              g.message = '正在启动生成任务...';
              g.started_at = new Date().toISOString();
              g.cancel_requested = false;
            } else {
              g.stage = 'idle';
              g.message = '空闲';
              g.cancel_requested = false;
            }
            g.last_progress_at = new Date().toISOString();
            renderGenerationOverlay();
            updateStatusText();
          }

          function finalizeGeneration(resultPath, message, ok) {
            var g = generationState();
            g.generating = false;
            g.stage = ok ? 'completed' : 'error';
            g.message = ok ? '生成完成' : '生成结束';
            g.cancel_requested = false;
            g.last_progress_at = new Date().toISOString();

            if (resultPath) showResultImage(resultPath);
            forceUnlockGenerationUi();
            renderGenerationOverlay();
            updateStatusText();
            if (message) showToast(message, !!ok);
          }

          function forceUnlockGenerationUi() {
            var overlay = document.getElementById('overlay');
            var generateBtn = document.getElementById('generateBtn');
            var cancelBtn = document.getElementById('cancelGenBtn');
            var forceBtn = document.getElementById('forceResetBtn');

            if (overlay) overlay.className = 'overlay';
            if (generateBtn) generateBtn.disabled = false;
            if (cancelBtn) cancelBtn.disabled = true;
            if (forceBtn) forceBtn.disabled = true;
          }

          function logClientError(where, error) {
            try {
              callRuby('client_log', where + ': ' + (error && error.message ? error.message : error));
            } catch (e) {}
          }

          function showToast(message, ok) {
            var toast = document.getElementById('toast');
            toast.textContent = normalizeMessage(message);
            toast.className = 'toast show ' + (ok ? 'ok' : '');
            setTimeout(function() { toast.className = 'toast'; }, 4500);
          }

          function bindClick(id, handler) {
            var el = document.getElementById(id);
            if (!el) {
              logClientError('bindClick', 'missing #' + id);
              return false;
            }
            el.onclick = function(event) {
              try {
                if (event && event.preventDefault) event.preventDefault();
                handler();
              } catch (e) {
                showToast('按钮执行异常: ' + id + ' - ' + (e && e.message ? e.message : e), false);
                logClientError('button.' + id, e);
              }
              return false;
            };
            return true;
          }

          function capture() {
            dispatch('capture', { aspect_ratio: selectedCaptureAspectRatio() });
          }
          function uploadImage() { dispatch('upload_image'); }
          function clearInput() { dispatch('clear_input'); }
          function addReference() { dispatch('add_reference'); }
          function cancelGeneration() { dispatch('cancel_generation'); }
          function forceResetGeneration() { dispatch('force_reset_generation'); }

          function removeRefByIndex(index) {
            var ref = (state.references || [])[index];
            if (ref) dispatch('remove_reference', { id: ref.id });
          }

          function generate() {
            var prompt = document.getElementById('promptInput').value;
            var resolution = selectedResolution();
            var aspectRatio = selectedAspectRatio();
            var controlWeight = selectedControlWeight();
            storageSet('sketchai_resolution', resolution);
            storageSet('sketchai_aspect_ratio', aspectRatio);
            storageSet('sketchai_control_weight', controlWeight.toFixed(2));
            syncPromptDraft();
            dispatch('generate', { prompt: prompt, resolution: resolution, aspect_ratio: aspectRatio, control_weight: controlWeight });
          }

          function openSettings() { dispatch('open_settings'); }
          function openHistory() { dispatch('open_history'); }

          function openCurrentResult() {
            if (currentResult) {
              dispatch('open_file', { path: currentResult });
            } else if (state.output_dir) {
              dispatch('open_file', { path: state.output_dir });
            } else {
              showToast('暂无可打开的生成图', false);
            }
          }

          function updatePromptCount() {
            document.getElementById('promptCount').textContent = document.getElementById('promptInput').value.length + '/1000';
          }

          function moveHistoryPage(kind, delta) {
            if (kind === 'image') {
              imageHistoryPage = Math.max(0, imageHistoryPage + delta);
            } else {
              promptHistoryPage = Math.max(0, promptHistoryPage + delta);
            }
            renderHistory();
          }

          function startWatchdog() {
            if (watchdogTimer) return;
            watchdogTimer = setInterval(function() {
              renderGenerationOverlay();
              updateStatusText();
            }, 1000);
          }

          function bindStaticEvents() {
            bindClick('settingsBtn', openSettings);
            bindClick('clearInputBtn', clearInput);
            bindClick('captureBtn', capture);
            bindClick('uploadBtn', uploadImage);
            bindClick('generateBtn', generate);
            bindClick('openFileBtn', openCurrentResult);
            bindClick('imageHistoryPrev', function() { moveHistoryPage('image', -1); });
            bindClick('imageHistoryNext', function() { moveHistoryPage('image', 1); });
            bindClick('promptHistoryPrev', function() { moveHistoryPage('prompt', -1); });
            bindClick('promptHistoryNext', function() { moveHistoryPage('prompt', 1); });
            bindClick('clearPromptHistoryBtn', clearPromptHistory);
            var viewAll = document.getElementById('viewAllHistoryBtn');
            if (viewAll) viewAll.onclick = openHistory;
            bindClick('cancelGenBtn', cancelGeneration);
            bindClick('forceResetBtn', forceResetGeneration);
          }

          function bindDynamicEvents() {
            if (window._sketchai_main_panel_dynamic_bound) { return; }
            window._sketchai_main_panel_dynamic_bound = true;
            document.addEventListener('click', function(event) {
              var target = event.target;
              var action = null;
              var index;
              while (target && target !== document) {
                if (target.getAttribute) {
                  action = target.getAttribute('data-action');
                  if (action) { break; }
                }
                target = target.parentNode;
              }
              if (!action) { return; }
              if (action === 'clear-input') { clearInput(); return; }
              if (action === 'add-ref') { addReference(); return; }
              if (action === 'remove-ref') { index = parseInt(target.getAttribute('data-index') || '-1', 10); if (index >= 0) { removeRefByIndex(index); } return; }
              if (action === 'show-history') { index = parseInt(target.getAttribute('data-index') || '-1', 10); if (index >= 0) { showHistoryResult(index); } return; }
              if (action === 'use-prompt-history') { index = parseInt(target.getAttribute('data-index') || '-1', 10); if (index >= 0) { usePromptHistory(index); } return; }
              if (action === 'delete-prompt-history') { index = parseInt(target.getAttribute('data-index') || '-1', 10); if (index >= 0) { deletePromptHistory(index); } return; }
              if (action === 'preview-result') { openImageViewer(currentResult); return; }
              if (action === 'close-viewer') { closeImageViewer(); return; }
            }, false);
          }
          function bindGenerationSettings() {
            var resolutionSelect = document.getElementById('resolutionSelect');
            var buttons = document.querySelectorAll('.ratio-btn');
            var captureButtons = document.querySelectorAll('.capture-ratio-btn');
            var controlWeightRange = document.getElementById('controlWeightRange');
            var i;

            resolutionSelect.onchange = function() {
              storageSet('sketchai_resolution', resolutionSelect.value);
            };

            for (i = 0; i < buttons.length; i++) {
              buttons[i].onclick = function() {
                setAspectRatio(this.getAttribute('data-ratio'));
              };
            }

            for (i = 0; i < captureButtons.length; i++) {
              captureButtons[i].onclick = function() {
                setCaptureAspectRatio(this.getAttribute('data-ratio'));
              };
            }

            if (controlWeightRange) {
              controlWeightRange.oninput = function() {
                setControlWeight(this.value);
              };
            }
          }

          window.updateMainState = updateMainState;
          window.showResultImage = showResultImage;
          window.setGeneratingState = setGeneratingState;
          window.finalizeGeneration = finalizeGeneration;
          window.forceUnlockGenerationUi = forceUnlockGenerationUi;
          window.showToast = showToast;

          window.bootMainPanel = function() {
            document.getElementById('statusText').textContent = '界面已加载，正在连接 SketchUp...';
            bindStaticEvents();
            bindDynamicEvents();
            bindGenerationSettings();
            startWatchdog();
            document.getElementById('promptInput').addEventListener('input', function() {
              updatePromptCount();
              syncPromptDraft();
            });
            document.getElementById('imageViewer').addEventListener('wheel', function(e) {
              e.preventDefault();
              zoomImageViewer(e.deltaY < 0 ? 0.15 : -0.15);
            });
            window._sketchai_main_panel_ready = true;
            callRuby('refresh', '');
            setTimeout(function() {
              if (!window._sketchai_state_loaded) {
                document.getElementById('statusText').textContent = '界面已加载，但未收到 SketchUp 数据回传';
              }
            }, 1000);
          };

          if (document.readyState === 'loading') {
            document.addEventListener('DOMContentLoaded', window.bootMainPanel);
          } else {
            window.bootMainPanel();
          }
        })();
      JS
    end

    def generate_html
      <<~HTML
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
          <meta charset="UTF-8">
          <style>
            *{box-sizing:border-box} html,body{width:100%;height:100%;overflow:hidden} body{margin:0;background:#171819;color:#e8e8e8;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI','Microsoft YaHei',sans-serif;font-size:12px;}
            .top{height:48px;background:#1f2022;border-bottom:1px solid #2d2f33;display:flex;align-items:center;justify-content:space-between;padding:0 18px;}
            .brand{display:flex;align-items:center;gap:10px;font-weight:700}.logo{width:24px;height:24px;border-radius:8px;background:#2f80ed;display:grid;place-items:center;color:white}.actions{display:flex;gap:8px}.iconbtn{background:#2a2c2f;border:1px solid #3a3d42;color:#d8d8d8;border-radius:8px;padding:7px 10px;cursor:pointer}.iconbtn:hover{background:#34373b}
            .layout{height:calc(100vh - 48px);display:grid;grid-template-columns:300px 1fr;background:#1b1c1e;overflow:hidden}.side{background:#222426;border-right:1px solid #303236;padding:12px;overflow:hidden}.main{padding:14px;overflow:hidden;display:grid;grid-template-rows:32px minmax(0,1fr) minmax(0,1fr);gap:10px}.section{background:#282a2d;border:1px solid #303338;border-radius:10px;padding:12px;margin-bottom:10px}.section h3{font-size:14px;margin:0 0 10px;color:#f2f2f2}.row{display:flex;gap:8px}.btn{border:0;border-radius:8px;padding:8px 11px;background:#33363a;color:#eee;cursor:pointer}.btn:hover{background:#3d4146}.btn:disabled{opacity:.55;cursor:not-allowed}.btn.primary{width:100%;height:42px;background:linear-gradient(90deg,#2f80ed,#6c5ce7);font-weight:700}.muted{color:#8f949c;font-size:11px}.capture-ratio-row{display:flex;align-items:center;gap:7px;margin-top:8px}.capture-ratios{display:grid;grid-template-columns:repeat(4,1fr);gap:5px;flex:1}.capture-ratio-btn{border:1px solid #3a3d42;background:#25272a;color:#d7dbe1;border-radius:7px;padding:4px 0;font-size:10px;cursor:pointer}.capture-ratio-btn:hover,.capture-ratio-btn.active{border-color:#2f80ed;background:#26364a;color:#fff}.thumb{position:relative;border:2px dashed #2f80ed;border-radius:9px;height:128px;background:#1d1f21;display:grid;place-items:center;overflow:hidden}.thumb img{width:100%;height:100%;object-fit:contain}.close{position:absolute;right:6px;top:6px;background:#111;border:0;color:white;border-radius:50%;width:20px;height:20px;cursor:pointer}.prompt{width:100%;height:112px;background:#1f2124;color:#eee;border:1px solid #3a3d42;border-radius:8px;padding:8px;resize:none;overflow:auto;font-size:12px;line-height:1.28}.grid5{display:grid;grid-template-columns:repeat(5,1fr);gap:8px}.ref{height:52px;border:1px dashed #50545a;border-radius:8px;background:#202225;display:grid;place-items:center;cursor:pointer;position:relative;overflow:hidden}.ref img{width:100%;height:100%;object-fit:cover}.select{width:100%;background:#1f2124;color:#eee;border:1px solid #3a3d42;border-radius:7px;padding:8px}.ratio-grid{display:grid;grid-template-columns:repeat(5,1fr);gap:6px;margin-top:6px}.ratio-btn{border:1px solid #3a3d42;background:#25272a;color:#d7dbe1;border-radius:7px;padding:6px 0;font-size:11px;cursor:pointer}.ratio-btn:hover,.ratio-btn.active{border-color:#2f80ed;background:#26364a;color:#fff}.control-row{display:flex;align-items:center;justify-content:space-between;margin-top:8px}.range{width:100%;height:18px;accent-color:#2f80ed}.preview-pair{min-height:0;display:grid;grid-template-columns:1fr 1.15fr;gap:10px}.preview-col{min-height:0;display:grid;grid-template-rows:24px minmax(0,1fr)}.pane-title{font-size:13px;font-weight:700;color:#f2f2f2}.result{min-height:0;background:#252729;border:1px solid #303338;border-radius:10px;display:flex;align-items:center;justify-content:center;position:relative;overflow:hidden;padding:10px}.input-preview-img,.result-img{display:block;width:auto!important;height:auto!important;max-width:100%;max-height:100%;object-fit:contain!important;object-position:center center}.empty{text-align:center;color:#777}.empty .ico{font-size:48px;opacity:.25}.titleline{display:flex;align-items:center;justify-content:space-between;margin:0}.titleline h3{font-size:15px}.history{min-height:0;display:grid;grid-template-columns:repeat(5,1fr);grid-auto-rows:minmax(82px,1fr);gap:10px;overflow:hidden}.hist{background:#222426;border:1px solid #33363a;border-radius:8px;overflow:hidden;cursor:pointer}.hist img{width:100%;height:82px;object-fit:cover;background:#191a1c}.hist .txt{padding:6px;font-size:11px;color:#bbb;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}.toast{position:fixed;top:64px;left:50%;transform:translateX(-50%);background:#2b211f;border:1px solid #e05b5b;color:#ffb4b4;border-radius:10px;padding:12px 20px;z-index:9;display:none;max-width:620px;white-space:pre-wrap}.toast.ok{background:#1d2c22;border-color:#33a852;color:#bdf5c9}.toast.show{display:block}.overlay{position:fixed;inset:0;background:rgba(0,0,0,.45);display:none;align-items:center;justify-content:center;z-index:8}.overlay.show{display:flex}.box{background:#25272a;border:1px solid #3a3d42;border-radius:14px;padding:28px 38px;text-align:center}.spin{width:38px;height:38px;border:4px solid #3a3d42;border-top-color:#2f80ed;border-radius:50%;animation:spin 1s linear infinite;margin:0 auto 14px}@keyframes spin{to{transform:rotate(360deg)}}
            .side{padding:7px 10px}.section{padding:8px 10px;margin-bottom:6px}.section h3{font-size:13px;margin-bottom:5px}.titleline{margin-bottom:5px}.row{gap:7px}.btn{padding:6px 10px;font-size:12px}.btn.primary{height:36px;margin-top:1px}.capture-ratio-row{margin-top:6px}.thumb{height:92px}.ref{height:36px}.grid5{gap:7px}.section p.muted{margin:5px 0 0;line-height:1.2}.prompt{height:76px;font-size:11px;line-height:1.2}.select{padding:6px;font-size:12px}.ratio-grid{gap:5px}.ratio-btn{padding:5px 0}.side .section:nth-of-type(4){padding:7px 10px}.side .section:nth-of-type(4) h3{margin-bottom:5px}.side #statusText{font-size:11px;margin-top:5px;line-height:1.2}.empty{font-size:12px}
            .history-split{min-height:0;height:100%;display:grid;grid-template-rows:1fr 1fr;gap:8px;overflow:hidden}.history-block{min-height:0;overflow:hidden}.history-head{height:24px;display:flex;align-items:center;justify-content:space-between}.history-head h3{margin:0;font-size:13px}.history-nav{display:flex;align-items:center;gap:6px}.navbtn{width:24px;height:22px;border:1px solid #3a3d42;background:#2a2c2f;color:#ddd;border-radius:6px;cursor:pointer}.navbtn:disabled{opacity:.35;cursor:not-allowed}.image-history{height:calc(100% - 24px);grid-template-columns:repeat(5,1fr);grid-auto-rows:1fr}.image-history .hist{height:100%;display:flex;flex-direction:column}.image-history .hist img{height:auto;min-height:0;flex:1 1 auto}.image-history .hist .txt{flex:0 0 auto}.prompt-history{height:calc(100% - 24px);display:grid;grid-template-columns:repeat(4,1fr);gap:8px;overflow:hidden}.prompt-card{position:relative;background:#222426;border:1px solid #33363a;border-radius:8px;padding:7px 28px 7px 7px;cursor:pointer;overflow:hidden}.prompt-card:hover{border-color:#2f80ed}.prompt-delete{position:absolute;right:6px;top:6px;width:18px;height:18px;border:1px solid #454950;background:#2b2e33;color:#b8bdc6;border-radius:50%;font-size:12px;line-height:14px;cursor:pointer}.prompt-delete:hover{background:#5a1f24;color:#fff;border-color:#74272e}.prompt-card-text{font-size:11px;line-height:1.25;color:#ddd;height:70%;overflow:hidden}.prompt-card-meta{font-size:10px;color:#8f949c;margin-top:4px}.clickable-img{cursor:zoom-in}.image-viewer{position:fixed;inset:0;z-index:20;display:none;background:rgba(0,0,0,.82);align-items:center;justify-content:center;padding:36px;overflow:hidden}.image-viewer.show{display:flex}.image-viewer img{max-width:96vw;max-height:92vh;object-fit:contain;border-radius:10px;box-shadow:0 20px 80px rgba(0,0,0,.5);background:#111;transform-origin:center center;transition:transform .08s ease-out}.viewer-close{position:fixed;right:22px;top:18px;width:34px;height:34px;border:1px solid #555;background:#1f2022;color:#fff;border-radius:50%;font-size:22px;line-height:30px;cursor:pointer}.viewer-close:hover{background:#333}.box{width:min(560px,92vw);padding:24px;text-align:left;box-shadow:0 24px 70px rgba(0,0,0,.36)}.box-head{display:flex;align-items:center;gap:14px;margin-bottom:12px}.box-head .spin{margin:0;flex:0 0 auto}.box-title{font-weight:700;color:#fff}.box-sub{font-size:12px;color:#a0a6af;margin-top:4px}.watchdog{display:none;margin:12px 0;padding:10px 12px;border-radius:8px;background:#392c18;border:1px solid #d28b35;color:#ffd59a;font-size:12px;line-height:1.5}.watchdog.show{display:block}.overlay-actions{display:flex;gap:10px;margin:14px 0}.btn.warn{background:#5a3a16}.btn.warn:hover{background:#70491b}.btn.danger{background:#5a1f24}.btn.danger:hover{background:#74272e}.overlay-log{max-height:150px;overflow:auto;background:#1b1d20;border:1px solid #343840;border-radius:8px;padding:10px;font-size:12px}.log-item{display:flex;gap:8px;line-height:1.5;color:#c9cdd4}.log-item.success{color:#bdf5c9}.log-item.warning{color:#ffd59a}.log-item.error{color:#ffb4b4}.log-time{color:#7f8792;min-width:58px}.log-empty{color:#747b85}
          </style>
        </head>
        <body>
          <div class="top">
            <div class="brand"><div class="logo">AI</div><span>SketchAI Renderer</span></div>
            <div class="actions">
              <button class="iconbtn" id="settingsBtn" type="button">\u8bbe\u7f6e</button>
            </div>
          </div>
          <div class="layout">
            <aside class="side">
              <div class="section">
                <div class="titleline"><h3>\u8f93\u5165\u56fe\u7247</h3><button class="btn" id="clearInputBtn" type="button">\u6e05\u7a7a</button></div>
                <div class="row"><button class="btn" id="captureBtn" type="button">SU\u622a\u56fe</button><button class="btn" id="uploadBtn" type="button">\u672c\u5730\u4e0a\u4f20</button></div>
                <div class="capture-ratio-row"><span class="muted">\u622a\u56fe\u6bd4\u4f8b</span><div class="capture-ratios"><button class="capture-ratio-btn active" type="button" data-ratio="1:1">1:1</button><button class="capture-ratio-btn" type="button" data-ratio="16:9">16:9</button><button class="capture-ratio-btn" type="button" data-ratio="9:16">9:16</button><button class="capture-ratio-btn" type="button" data-ratio="4:3">4:3</button></div></div>
                <div id="inputThumb" style="display:none"></div>
              </div>
              <div class="section"><h3>\u53c2\u8003\u56fe <span class="muted" id="refCount">0/5</span></h3><div class="grid5" id="refGrid"></div><p class="muted">\u5f53 API \u652f\u6301\u591a\u56fe\u8f93\u5165\u65f6\uff0c\u53c2\u8003\u56fe\u4f1a\u4e00\u8d77\u53d1\u9001\u3002</p></div>
              <div class="section">
                <div class="titleline"><h3>\u63cf\u8ff0\u8bcd</h3><span class="muted" id="promptCount">0/1000</span></div>
                <textarea id="promptInput" class="prompt" placeholder="\u63cf\u8ff0\u4f60\u60f3\u8981\u7684\u98ce\u683c\u3001\u6750\u8d28\u3001\u5149\u7167\u548c\u6c1b\u56f4..."></textarea>
              </div>
              <div class="section"><h3>\u751f\u6210\u8bbe\u7f6e</h3><label class="muted">\u8f93\u51fa\u5206\u8fa8\u7387</label><select id="resolutionSelect" class="select"><option value="1024x1024">1K (1024)</option><option value="2048x2048">2K (2048)</option><option value="4096x4096">4K (4096)</option></select><div style="height:7px"></div><label class="muted">\u751f\u6210\u6bd4\u4f8b</label><div class="ratio-grid"><button class="ratio-btn active" type="button" data-ratio="1:1">1:1</button><button class="ratio-btn" type="button" data-ratio="16:9">16:9</button><button class="ratio-btn" type="button" data-ratio="9:16">9:16</button><button class="ratio-btn" type="button" data-ratio="4:3">4:3</button><button class="ratio-btn" type="button" data-ratio="3:4">3:4</button></div><div class="control-row"><label class="muted">\u6a21\u578b\u7ea6\u675f\u5f3a\u5ea6</label><span class="muted" id="controlWeightValue">0.90</span></div><input id="controlWeightRange" class="range" type="range" min="0" max="1" step="0.01" value="0.9"></div>
              <button class="btn primary" id="generateBtn" type="button">\u5f00\u59cb\u751f\u6210</button>
              <p class="muted" style="margin-top:12px" id="statusText"></p>
            </aside>
            <main class="main">
              <div class="titleline"><h3>\u751f\u6210\u9884\u89c8</h3><button class="btn" id="openFileBtn" type="button">\u6253\u5f00\u6587\u4ef6</button></div>
              <div class="preview-pair">
                <div class="preview-col">
                  <div class="pane-title">SU\u622a\u56fe</div>
                  <div class="result input-preview" id="inputPreviewPanel"><div class="empty"><div class="ico">SU</div><div>\u7b49\u5f85 SU \u622a\u56fe</div><div class="muted">\u70b9\u51fb\u5de6\u4fa7 SU\u622a\u56fe \u540e\u663e\u793a\u5728\u8fd9\u91cc</div></div></div>
                </div>
                <div class="preview-col">
                  <div class="pane-title">\u751f\u6210\u6548\u679c\u56fe</div>
                  <div class="result" id="resultPanel"><div class="empty"><div class="ico">IMG</div><div>\u7b49\u5f85\u751f\u6210</div><div class="muted">\u751f\u6210\u540e\u4f1a\u81ea\u52a8\u4fdd\u5b58\u5e76\u663e\u793a\u5728\u8fd9\u91cc</div></div></div>
                </div>
              </div>
              <div class="history-split">
                <div class="history-block">
                  <div class="history-head"><h3>\u5386\u53f2\u56fe\u7247</h3><div class="history-nav"><button class="navbtn" id="imageHistoryPrev" type="button">&lt;</button><span class="muted" id="imageHistoryPage">0/0</span><button class="navbtn" id="imageHistoryNext" type="button">&gt;</button></div></div>
                  <div class="history image-history" id="imageHistoryGrid"></div>
                </div>
                <div class="history-block">
                  <div class="history-head"><h3>\u5386\u53f2\u63d0\u793a\u8bcd</h3><div class="history-nav"><button class="navbtn" id="clearPromptHistoryBtn" type="button" title="\u6e05\u7a7a\u5168\u90e8\u63d0\u793a\u8bcd\u5386\u53f2">\u6e05</button><button class="navbtn" id="promptHistoryPrev" type="button">&lt;</button><span class="muted" id="promptHistoryPage">0/0</span><button class="navbtn" id="promptHistoryNext" type="button">&gt;</button></div></div>
                  <div class="prompt-history" id="promptHistoryGrid"></div>
                </div>
              </div>
            </main>
          </div>
          <div class="overlay" id="overlay">
            <div class="box">
              <div class="box-head">
                <div class="spin"></div>
                <div>
                  <div class="box-title" id="overlayStatus">AI 正在生成效果图...</div>
                  <div class="box-sub" id="overlayDetail">任务已在后台执行，避免 SketchUp 界面卡死。</div>
                </div>
              </div>
              <div class="watchdog" id="overlayWarning"></div>
              <div class="overlay-actions">
                <button class="btn warn" id="cancelGenBtn" type="button">取消生成</button>
                <button class="btn danger" id="forceResetBtn" type="button">强制恢复</button>
              </div>
              <div class="overlay-log" id="overlayLog"><div class="log-empty">等待生成日志...</div></div>
            </div>
          </div>
          <div class="toast" id="toast"></div>
          <div class="image-viewer" id="imageViewer" data-action="close-viewer">
            <button class="viewer-close" type="button" data-action="close-viewer">×</button>
            <img id="imageViewerImg" alt="生成效果图预览">
          </div>
          <script>
            #{main_panel_script}
          </script>
        </body>
        </html>
      HTML
    end
  end
end

