# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'

PROJECT_ROOT = File.expand_path('..', __dir__)
$LOAD_PATH.unshift(PROJECT_ROOT) unless $LOAD_PATH.include?(PROJECT_ROOT)

require_relative '../utils/encryption'
require_relative '../lib/structures'
require_relative '../modules/providers/base_provider'
require_relative '../modules/providers/openai_compatible_provider'
require_relative '../modules/api_manager'

module SketchAI
  PLUGIN_VERSION = 'smoke-test' unless const_defined?(:PLUGIN_VERSION)
end

class SmokeFailure < StandardError; end

def assert!(condition, message)
  raise SmokeFailure, message unless condition
end

Dir.mktmpdir('sketchai_smoke_') do |dir|
  store = SketchAI::ConfigStore.new(config_dir: dir)
  manager = SketchAI::ApiManager.new(config_store: store)

  assert!(manager.provider == 'openai_compatible', 'default provider should be locked to official proxy')
  assert!(manager.base_url == SketchAI::ApiManager::DEFAULT_BASE_URL, 'base url should be locked to official proxy')
  assert!(manager.model == SketchAI::ApiManager::LOCKED_MODEL, 'model should be locked')

  invalid_url = manager.set_base_url('https://example.com')
  assert!(!invalid_url[:success], 'base url changes should be blocked')
  assert!(manager.base_url == SketchAI::ApiManager::DEFAULT_BASE_URL, 'blocked base url should not persist')

  invalid_provider = manager.update_provider(provider: 'custom_http', base_url: 'https://example.com', model: 'demo-model')
  assert!(!invalid_provider[:success], 'provider changes should be blocked')
  assert!(manager.provider == 'openai_compatible', 'blocked provider should not persist')

  save_result = manager.set_api_key(
    'demo-key',
    base_url: 'https://example.com/',
    provider: 'custom_http',
    model: 'demo-model',
    provider_options: {
      debug_http: true,
      nested: { send_screenshot: false }
    }
  )
  assert!(save_result[:success], 'valid card key save should succeed')
  assert!(manager.base_url == SketchAI::ApiManager::DEFAULT_BASE_URL, 'base url should stay locked')
  assert!(manager.provider == 'openai_compatible', 'provider should stay locked')
  assert!(manager.model == SketchAI::ApiManager::LOCKED_MODEL, 'model should stay locked')
  assert!(manager.provider_options == SketchAI::ApiManager::LOCKED_PROVIDER_OPTIONS, 'provider options should stay locked')

  prompt_result = manager.generate_image(prompt: '   ')
  assert!(prompt_result[:error_code] == 'INVALID_PROMPT', 'blank prompt should be rejected')

  provider = manager.provider_instance
  assert!(provider.send(:debug_http?) == false, 'debug_http should stay disabled in locked mode')

  parsed = provider.send(:extract_image_result, {
    'data' => {
      'status' => 1,
      'response' => '["https://example.com/render.png"]'
    }
  })
  assert!(parsed[:status] == 'completed', 'numeric status 1 should mean completed')
  assert!(parsed[:image_url] == 'https://example.com/render.png', 'JSON string response should expose image url')

  pending = provider.send(:extract_image_result, { 'data' => { 'status' => 0 } })
  assert!(pending[:status] == 'pending', 'numeric status 0 should mean pending')

  failed = provider.send(:extract_image_result, { 'data' => { 'status' => -1 } })
  assert!(failed[:status] == 'failed', 'numeric status -1 should mean failed')
end

puts 'SMOKE TEST OK'
