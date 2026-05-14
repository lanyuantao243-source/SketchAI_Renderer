# frozen_string_literal: true

require 'json'
require 'fileutils'
require 'time'

module SketchAI
  # ============================================================================
  # 提示词管理模块 - 模板、历史、保存与导出
  #
  # 功能：
  # - 内置建筑、室内、景观场景提示词模板
  # - 自动保存每次使用的提示词到 txt（按日期命名）
  # - 保存最近 10 条历史，支持复用
  # - 支持单条或批量导出提示词为 txt
  # ============================================================================
  class PromptManager
    MAX_HISTORY = 10

    # 内置模板
    BUILTIN_TEMPLATES = {
      '建筑外观' => '现代建筑外观，写实风格，自然光线，高质量渲染，精细材质，环境光遮蔽，全局光照',
      '室内设计' => '现代室内设计，温馨氛围，柔和灯光，写实材质，高品质渲染，景深效果',
      '景观园林' => '景观园林设计，自然环境，绿植丰富，写实风格，日光照射，高质量渲染'
    }.freeze

    attr_reader :history_dir, :output_dir, :current_prompt

    def initialize(output_dir: nil, history_dir: nil)
      @output_dir = output_dir || File.join(ENV['USERPROFILE'] || ENV['HOME'] || '.', 'SketchAI_Renderer', 'prompts')
      @history_dir = history_dir || File.join(@output_dir, 'history')
      @current_prompt = ''
      @history = []

      FileUtils.mkdir_p(@output_dir)
      FileUtils.mkdir_p(@history_dir)
      load_history
    end

    # 获取可用模板列表
    def available_templates
      BUILTIN_TEMPLATES.map { |name, content| { name: name, content: content } }
    end

    # 应用模板
    def apply_template(name)
      content = BUILTIN_TEMPLATES[name]
      return nil unless content
      @current_prompt = content
      content
    end

    # 设置当前提示词
    def set_prompt(prompt)
      @current_prompt = prompt.to_s.strip
    end

    # 保存提示词到历史
    def save_prompt(prompt)
      return if prompt.to_s.strip.empty?
      prompt = prompt.strip
      @current_prompt = prompt

      # 去重：忽略空格、换行和常见标点差异，相同提示词移到最前。
      @history.reject! { |item| prompt_key(item) == prompt_key(prompt) }
      @history.unshift(prompt)
      @history = @history.first(MAX_HISTORY)

      # 保存到文件
      save_history_to_file
      save_prompt_to_daily_file(prompt)
    end

    # 获取历史列表
    def recent_history
      @history.dup
    end

    # 使用历史提示词
    def use_history(index)
      return nil if index < 0 || index >= @history.size
      @current_prompt = @history[index]
    end

    # 导出单条提示词
    def export_prompt(prompt, filepath)
      File.write(filepath, prompt, encoding: 'UTF-8')
    end

    # 批量导出所有历史提示词
    def export_all_history(dir = nil)
      target_dir = dir || @output_dir
      FileUtils.mkdir_p(target_dir)

      exported = []
      @history.each_with_index do |prompt, i|
        filename = "prompt_#{Time.now.strftime('%Y%m%d')}_#{i + 1}.txt"
        filepath = File.join(target_dir, filename)
        File.write(filepath, prompt, encoding: 'UTF-8')
        exported << filepath
      end
      exported
    end

    # Delete one prompt history entry by normalized content.
    def delete_history(prompt)
      key = prompt_key(prompt)
      return false if key.empty?

      before_size = @history.size
      @history.reject! { |item| prompt_key(item) == key }
      changed = @history.size != before_size
      save_history_to_file if changed
      changed
    end

    # Clear prompt history shortcuts.
    def clear_history
      @history = []
      save_history_to_file
    end

    private

    def load_history
      history_file = File.join(@history_dir, 'history.json')
      return unless File.exist?(history_file)
      @history = JSON.parse(File.read(history_file, encoding: 'UTF-8'))
      compact_history!
    rescue
      @history = []
    end

    def compact_history!
      seen = {}
      @history = Array(@history).each_with_object([]) do |prompt, result|
        key = prompt_key(prompt)
        next if key.empty? || seen[key]

        seen[key] = true
        result << prompt.to_s.strip
      end.first(MAX_HISTORY)
    end

    def prompt_key(prompt)
      text = prompt.to_s.downcase
      text = text.gsub(/[\u{3000}\u{3001}\u{3002}\u{ff01}\u{ff0c}\u{ff1a}\u{ff1b}\u{ff1f}\u{2018}\u{2019}\u{201c}\u{201d}\u{ff08}\u{ff09}\u{3010}\u{3011}\u{300a}\u{300b},.!?;:"'()\[\]{}<>\r\n\t]+/, ' ')
      tokens = text.split(/\s+/).reject(&:empty?)
      tokens = collapse_repeated_tokens(tokens)
      tokens.join.gsub(/\s+/, '')
    end

    def collapse_repeated_tokens(tokens)
      tokens.each_with_object([]) do |token, result|
        result << token unless result.last == token
      end
    end

    def save_history_to_file
      history_file = File.join(@history_dir, 'history.json')
      File.write(history_file, JSON.generate(@history), encoding: 'UTF-8')
    end

    def save_prompt_to_daily_file(prompt)
      date_str = Time.now.strftime('%Y-%m-%d')
      filepath = File.join(@history_dir, "#{date_str}.txt")
      timestamp = Time.now.strftime('%H:%M:%S')
      File.open(filepath, 'a', encoding: 'UTF-8') do |f|
        f.puts "[#{timestamp}] #{prompt}"
        f.puts "-" * 40
      end
    end
  end
end
