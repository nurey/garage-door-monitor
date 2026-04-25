FROM ruby:4.0.3

WORKDIR /app
COPY Gemfile Gemfile.lock ./
RUN bundle install
COPY . .
