# frozen_string_literal: true
DiscourseChatbot::Engine.routes.draw do
  post "/start_bot_convo" => "chatbot#start_bot_convo"
  namespace :mcp, path: "admin/mcp", constraints: AdminConstraint.new do
    resources :servers, only: %i[index show create update destroy] do
      post :refresh, on: :member
      post :approve, on: :member
    end
    resources :bindings, only: %i[create update destroy] do
      post :preview, on: :collection
      post :test, on: :member
    end
    resources :policies, only: %i[create update destroy]
    post "effective" => "servers#effective"
    get "tests/:id" => "bindings#result"
  end
end

Discourse::Application.routes.draw do
  mount ::DiscourseChatbot::Engine, at: "chatbot"
  get "/admin/plugins/discourse-chatbot/mcp(/*path)" => "discourse_chatbot/mcp/servers#index",
      :constraints => AdminConstraint.new
end
