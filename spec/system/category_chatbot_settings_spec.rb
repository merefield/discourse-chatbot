# frozen_string_literal: true

require "rails_helper"

RSpec.describe DiscourseChatbot do
  fab!(:admin)
  fab!(:category, :category_with_definition)

  let(:category_page) { PageObjects::Pages::Category.new }
  let(:form) { PageObjects::Components::FormKit.new(".form-kit") }
  let(:changes_banner) { PageObjects::Components::DFloatingControlBar.new }

  before do
    SiteSetting.chatbot_enabled = true
    sign_in(admin)
  end

  it "saves the category-specific Chatbot prompt" do
    field_name = "custom_fields.chatbot_auto_response_additional_prompt"
    prompt = "Use the category-specific response tone."

    category_page.visit_settings(category)
    form.field(field_name).fill_in(prompt)
    changes_banner.click_save
    expect(changes_banner).to be_hidden

    page.refresh
    expect(form.field(field_name)).to have_value(prompt)
    expect(category.reload.custom_fields["chatbot_auto_response_additional_prompt"]).to eq(prompt)
  end
end
