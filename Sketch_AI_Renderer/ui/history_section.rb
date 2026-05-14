# frozen_string_literal: true

module SketchAI
  # ============================================================================
  # 历史记录界面 - 缩略图网格、搜索筛选、一键重新生成、删除
  # ============================================================================
  class HistorySection
    include UiHelper

    class << self
      attr_accessor :active_instance
    end

    DIALOG_WIDTH  = 800
    DIALOG_HEIGHT = 600
    DIALOG_TITLE  = '生成历史记录'

    def self.show(history_manager:, image_generator:)
      panel = new(history_manager: history_manager, image_generator: image_generator)
      panel.show
      self.active_instance = panel
      panel
    end

    def initialize(history_manager:, image_generator:)
      @history_manager = history_manager
      @image_generator = image_generator
      @dialog = nil
    end

    def show
      create_dialog
      bind_dialog_lifecycle(self.class)
      register_callbacks
      update_records
      @dialog.show
    end

    def close
      @dialog.close if @dialog
    end

    private

    def create_dialog
      @dialog = if html_dialog_available?
                  UI::HtmlDialog.new(
                    dialog_title: DIALOG_TITLE,
                    preferences_key: 'sketchai_history_section',
                    scrollable: false,
                    resizable: true,
                    width: DIALOG_WIDTH,
                    height: DIALOG_HEIGHT,
                    style: UI::HtmlDialog::STYLE_DIALOG
                  )
                else
                  UI::WebDialog.new(DIALOG_TITLE, true, 'sketchai_history_section',
                                    DIALOG_WIDTH, DIALOG_HEIGHT, 100, 100, true)
                end

      @dialog.set_html(generate_html)
    end

    def register_callbacks
      @dialog.add_action_callback('refresh') do
        update_records
      end

      @dialog.add_action_callback('search') do |_action_context, params|
        keyword = callback_value(params, 'keyword').to_s
        search(keyword)
      end

      @dialog.add_action_callback('filter_date') do |_action_context, params|
        date_str = callback_value(params, 'date').to_s
        filter_by_date(date_str)
      end

      @dialog.add_action_callback('regenerate') do |_action_context, params|
        record_id = callback_value(params, 'id').to_s
        regenerate(record_id)
      end

      @dialog.add_action_callback('delete') do |_action_context, params|
        record_id = callback_value(params, 'id').to_s
        delete_record(record_id)
      end

      @dialog.add_action_callback('upscale') do |_action_context, params|
        data = callback_params(params)
        record_id = data['id'].to_s
        multiplier = (data['multiplier'] || '2').to_f
        upscale(record_id, multiplier)
      end

      @dialog.add_action_callback('open_image') do |_action_context, params|
        path = callback_value(params, 'path').to_s
        open_image_file(path) if path
      end
    end

    def update_records
      records = @history_manager.all
      render_records(records)
    end

    def search(keyword)
      records = @history_manager.search(keyword)
      render_records(records)
    end

    def filter_by_date(date_str)
      records = date_str.empty? ? @history_manager.all : @history_manager.filter_by_date(date_str)
      render_records(records)
    end

    def render_records(records)
      exec_js('renderRecords', records.map(&:to_h))
    end

    def record_item_html(record)
      status_class = record.status == 'success' ? 'success' : 'failed'
      image_html = if record.output_path && File.exist?(record.output_path)
                     "<img src=\"file:///#{record.output_path}\" alt=\"preview\">"
                   else
                     '<div class="no-image">无图</div>'
                   end

      <<~HTML
        <div class="record-item" data-id="#{record.id}">
          <div class="record-thumb">#{image_html}</div>
          <div class="record-info">
            <div class="record-prompt">#{record.prompt.to_s[0, 50]}...</div>
            <div class="record-meta">
              <span class="status #{status_class}">#{record.status}</span>
              <span>#{record.resolution}</span>
              <span>#{record.timestamp}</span>
            </div>
          </div>
          <div class="record-actions">
            <button onclick="regenerate('#{record.id}')">重新生成</button>
            <button onclick="upscale('#{record.id}', 2)">2x 放大</button>
            <button onclick="upscale('#{record.id}', 1.5)">1.5x 放大</button>
            <button onclick="openImage('#{record.output_path}')">打开</button>
            <button onclick="deleteRecord('#{record.id}')" class="delete">删除</button>
          </div>
        </div>
      HTML
    end

    def regenerate(record_id)
      record = @history_manager.get(record_id)
      return unless record

      result = @image_generator.generate(
        prompt: record.prompt,
        resolution: record.resolution,
        reference_images: Array(record.reference_images),
        screenshot: nil
      )

      if result[:success]
        exec_js('showMessage', '重新生成成功')
        update_records
      else
        exec_js('showMessage', result[:message])
      end
    end

    def upscale(record_id, multiplier)
      record = @history_manager.get(record_id)
      return unless record && record.output_path

      result = @image_generator.upscale(record.output_path, multiplier: multiplier)

      if result[:success]
        exec_js('showMessage', "放大成功: #{result[:resolution]}")
        update_records
      else
        exec_js('showMessage', result[:message])
      end
    end

    def delete_record(record_id)
      @history_manager.delete(record_id)
      update_records
      exec_js('showMessage', '已删除')
    end

    def open_image_file(path)
      return open_url(path) if remote_url?(path)
      return unless path && File.exist?(path)

      open_local_file(File.dirname(path))
    end

    def remote_url?(value)
      value.to_s.start_with?('http://', 'https://', 'data:image/')
    end

    def generate_html
      stats = @history_manager.stats
      <<~HTML
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
          <meta charset="UTF-8">
          <meta name="viewport" content="width=device-width, initial-scale=1.0">
          <style>
            * { margin: 0; padding: 0; box-sizing: border-box; }
            html, body { width: 100%; height: 100%; overflow: hidden; }
            body { font-family: -apple-system, BlinkMacSystemFont, "Microsoft YaHei", sans-serif; background: #171819; color: #e8e8e8; display: grid; grid-template-rows: auto auto auto minmax(0, 1fr); }
            .header { background: #1f2022; color: white; padding: 14px 18px; border-bottom: 1px solid #303236; }
            .header h2 { font-size: 18px; font-weight: 600; }
            .stats { display: flex; gap: 20px; padding: 12px 18px; background: #222426; border-bottom: 1px solid #303236; }
            .stat-item { font-size: 12px; color: #a0a6af; }
            .stat-item span { font-weight: 600; color: #fff; }
            .toolbar { display: flex; gap: 10px; padding: 12px 18px; background: #222426; }
            .search-input { flex: 1; padding: 8px 12px; border: 1px solid #3a3d42; border-radius: 6px; background: #1f2124; color: #eee; }
            .btn { padding: 8px 16px; border: none; border-radius: 6px; cursor: pointer; font-size: 13px; }
            .btn-primary { background: #2f80ed; color: white; }
            .btn-primary:hover { background: #256ed0; }
            .records-container { min-height: 0; padding: 14px; display: grid; grid-template-columns: repeat(3, 1fr); grid-auto-rows: minmax(145px, 1fr); gap: 12px; overflow: hidden; }
            .record-item { background: #222426; border: 1px solid #33363a; border-radius: 8px; padding: 10px; }
            .record-thumb { width: 100%; height: 92px; background: #111; border-radius: 8px; overflow: hidden; margin-bottom: 8px; }
            .record-thumb img { width: 100%; height: 100%; object-fit: contain; background: #111; }
            .record-thumb .no-image { width: 100%; height: 100%; display: flex; align-items: center; justify-content: center; color: #999; }
            .record-info { margin-bottom: 12px; }
            .record-prompt { font-size: 12px; color: #e8e8e8; margin-bottom: 6px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
            .record-meta { display: flex; gap: 12px; font-size: 12px; color: #999; }
            .record-meta .success { color: #27ae60; }
            .record-meta .failed { color: #e74c3c; }
            .record-actions { display: flex; gap: 8px; flex-wrap: wrap; }
            .record-actions button { padding: 5px 9px; border: 1px solid #3a3d42; background: #282a2d; color: #eee; border-radius: 4px; cursor: pointer; font-size: 11px; }
            .record-actions button:hover { border-color: #667eea; color: #667eea; }
            .record-actions button.delete:hover { border-color: #e74c3c; color: #e74c3c; }
            .empty-state { text-align: center; padding: 60px 20px; color: #999; }
            .toast {
              position: fixed;
              top: 20px;
              left: 50%;
              transform: translateX(-50%);
              background: #2c3e50;
              color: white;
              padding: 10px 18px;
              border-radius: 8px;
              font-size: 13px;
              z-index: 1001;
              display: none;
              max-width: 92vw;
              white-space: pre-wrap;
              word-break: break-word;
            }
            .toast.show { display: block; animation: slideDown 0.3s ease; }
            @keyframes slideDown {
              from { opacity: 0; transform: translate(-50%, -20px); }
              to { opacity: 1; transform: translate(-50%, 0); }
            }
          </style>
        </head>
        <body>
          <div class="header">
            <h2>生成历史记录</h2>
          </div>
          <div class="stats">
            <div class="stat-item">总计: <span id="totalCount">#{stats[:total]}</span></div>
            <div class="stat-item">成功: <span id="successCount">#{stats[:success]}</span></div>
            <div class="stat-item">失败: <span id="failedCount">#{stats[:failed]}</span></div>
            <div class="stat-item">最新: <span id="latestTime">#{stats[:latest] || '-'}</span></div>
          </div>
          <div class="toolbar">
            <input type="text" class="search-input" id="searchInput" placeholder="搜索提示词..." onkeyup="handleSearch(event)">
            <input type="date" id="dateFilter" onchange="handleDateFilter(event)">
            <button class="btn btn-primary" onclick="refreshRecords()">刷新</button>
          </div>
          <div class="records-container" id="recordsContainer">
            <div class="empty-state">暂无生成记录</div>
          </div>
          <div class="toast" id="toast"></div>
          <script>
            let records = [];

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
              const text = normalizeString(path);
              if (!text) return '';
              if (/^https?:\/\//i.test(text) || text.indexOf('data:image/') === 0) return text;
              return 'file:///' + text.replace(/\\/g, '/');
            }

            function statusLabel(status) {
              return status === 'success' ? '成功' : '失败';
            }

            function updateStats(data) {
              const list = Array.isArray(data) ? data : [];
              const successCount = list.filter(r => r && r.status === 'success').length;
              const failedCount = list.filter(r => r && r.status !== 'success').length;
              const latest = list.find(r => r && r.timestamp);

              document.getElementById('totalCount').textContent = list.length;
              document.getElementById('successCount').textContent = successCount;
              document.getElementById('failedCount').textContent = failedCount;
              document.getElementById('latestTime').textContent = latest ? normalizeString(latest.timestamp) : '-';
            }

            function renderRecords(data) {
              records = data;
              updateStats(data);
              const container = document.getElementById('recordsContainer');
              if (!data || data.length === 0) {
                container.innerHTML = '<div class="empty-state">暂无生成记录</div>';
                return;
              }
              container.innerHTML = data.map(r => createRecordHTML(r)).join('');
            }

            function createRecordHTML(r) {
              const statusClass = r.status === 'success' ? 'success' : 'failed';
              const imgSrc = fileUrl(r.output_path);
              const imgHtml = imgSrc ? `<img src="${imgSrc}" alt="preview">` : '<div class="no-image">无图</div>';
              return `
                <div class="record-item" data-id="${r.id}">
                  <div class="record-thumb">${imgHtml}</div>
                  <div class="record-info">
                    <div class="record-prompt">${escapeHtml(r.prompt ? r.prompt.substring(0, 50) : '')}${r.prompt ? '...' : ''}</div>
                    <div class="record-meta">
                      <span class="${statusClass}">${statusLabel(r.status)}</span>
                      <span>${escapeHtml(r.resolution || '')}</span>
                      <span>${escapeHtml(r.timestamp || '')}</span>
                    </div>
                  </div>
                  <div class="record-actions">
                    <button data-action="regenerate" data-id="${escapeAttr(r.id)}">重新生成</button>
                    <button data-action="upscale" data-id="${escapeAttr(r.id)}" data-multiplier="2">2x</button>
                    <button data-action="upscale" data-id="${escapeAttr(r.id)}" data-multiplier="1.5">1.5x</button>
                    <button data-action="open-image" data-path="${escapeAttr(r.output_path || '')}">打开</button>
                    <button data-action="delete-record" data-id="${escapeAttr(r.id)}" class="delete">删除</button>
                  </div>
                </div>`;
            }

            function handleSearch(e) { if (e.key === 'Enter') search(); }
            function search() {
              const keyword = document.getElementById('searchInput').value;
              sketchup.search(JSON.stringify({ keyword: keyword }));
            }

            function handleDateFilter(e) {
              const date = e.target.value;
              sketchup.filter_date(JSON.stringify({ date: date }));
            }

            function refreshRecords() { sketchup.refresh(''); }
            function regenerate(id) { sketchup.regenerate(JSON.stringify({ id: id })); }
            function upscale(id, multiplier) { sketchup.upscale(JSON.stringify({ id: id, multiplier: multiplier })); }
            function deleteRecord(id) { if(confirm('确认删除?')) sketchup.delete(JSON.stringify({ id: id })); }
            function openImage(path) { if(path) sketchup.open_image(JSON.stringify({ path: path })); }

            function showMessage(msg) {
              const toast = document.getElementById('toast');
              toast.textContent = normalizeString(msg);
              toast.className = 'toast show';
              setTimeout(() => { toast.className = 'toast'; }, 3000);
            }

            function bindDynamicEvents() {
              if (window._sketchai_history_events_bound) return;
              window._sketchai_history_events_bound = true;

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

                if (action === 'regenerate') {
                  regenerate(target.getAttribute('data-id') || '');
                  return;
                }

                if (action === 'upscale') {
                  const multiplier = parseFloat(target.getAttribute('data-multiplier') || '2');
                  upscale(target.getAttribute('data-id') || '', multiplier);
                  return;
                }

                if (action === 'open-image') {
                  openImage(target.getAttribute('data-path') || '');
                  return;
                }

                if (action === 'delete-record') {
                  const id = target.getAttribute('data-id') || '';
                  if (id && confirm('确认删除这条记录吗？')) deleteRecord(id);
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
