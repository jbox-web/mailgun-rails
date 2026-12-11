# frozen_string_literal: true

require 'spec_helper'

# Handler a Processor dispatches to; instantiated inside the Ractor.
class RactorDeliveryHandler
  attr_reader :recipient

  def handle_delivered(event_payload)
    @recipient = event_payload.recipient
  end
end

# The transport-agnostic core (signature check, payload decoding, dispatch)
# holds no class-level state: these examples fail with Ractor::IsolationError
# as soon as it starts keeping some.
#
# Performance warnings are silenced along with the experimental ones: building
# an OpenStruct emits one, and the `warning` gem this suite loads cannot be
# called from a non-main Ractor.
# JRuby and TruffleRuby have no Ractor at all; Ractor#value, which the examples
# running code inside a Ractor rely on, came with Ruby 4.0.
ractor_value = defined?(Ractor) && Ractor.method_defined?(:value)

RSpec.describe 'Ractor compatibility', if: defined?(Ractor) do # rubocop:disable RSpec/DescribeClass
  let(:timestamp) { '1700000000' }
  let(:token) { 'a' * 50 }
  let(:signature) { OpenSSL::HMAC.hexdigest(OpenSSL::Digest.new('SHA256'), 'ractor-key', "#{timestamp}#{token}") }
  let(:auth_params) { Ractor.make_shareable({ 'signature' => signature, 'timestamp' => timestamp, 'token' => token }) }
  let(:event) { Ractor.make_shareable({ 'event' => 'delivered', 'recipient' => 'someone@example.net' }) }

  around do |example|
    # The performance category only exists from Ruby 3.3 on.
    names = RUBY_VERSION >= '3.3' ? %i[experimental performance] : %i[experimental]
    categories = names.index_with { |category| Warning[category] }
    categories.each_key { |category| Warning[category] = false }
    example.run
  ensure
    categories.each { |category, enabled| Warning[category] = enabled }
  end

  it 'exposes a shareable version string' do
    expect(Ractor.shareable?(MailgunRails::VERSION::STRING)).to be(true)
  end

  it 'accepts a valid signature inside a non-main Ractor', if: ractor_value do
    authentic = Ractor.new(auth_params) do |params|
      Mailgun::WebHook::Authenticator.new('ractor-key', params, now: Time.at(1_700_000_000).utc).authentic?
    end.value

    expect(authentic).to be(true)
  end

  it 'rejects a signature made with another key inside a non-main Ractor', if: ractor_value do
    authentic = Ractor.new(auth_params) do |params|
      Mailgun::WebHook::Authenticator.new('other-key', params, now: Time.at(1_700_000_000).utc).authentic?
    end.value

    expect(authentic).to be(false)
  end

  it 'dispatches an event to its handler inside a non-main Ractor', if: ractor_value do
    handled = Ractor.new(event) do |payload|
      RactorDeliveryHandler.new.tap { |host| Mailgun::WebHook::Processor.new(payload, host).run! }.recipient
    end.value

    expect(handled).to eq('someone@example.net')
  end
end
